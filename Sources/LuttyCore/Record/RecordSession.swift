import CoreMedia
import Darwin
import Foundation

/// Role of an external media attachment linked to a Capture session.
public enum RecordAttachmentRole: String, Codable, CaseIterable, Hashable, Sendable {
    case background
    case content
}

/// Errors thrown while validating, decoding, claiming, inspecting, or persisting a Capture take manifest.
public enum RecordSessionError: LocalizedError, Equatable, Sendable {
    case unsupportedVersion(found: Int, supported: ClosedRange<Int>)
    case payloadTooLarge(byteCount: Int, limit: Int)
    case malformedManifest(String)
    case invalidPath(String)
    case invalidTarget(String)
    case takeAlreadyOwned(path: String)
    case ownerClosed(path: String)
    case validationFailed(String)
    case ioFailed(operation: String, path: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedVersion(found, supported):
            if found > supported.upperBound {
                return "Session manifest version \(found) requires a newer version of Lutty (supported: \(supported.lowerBound)...\(supported.upperBound))."
            }
            return "Session manifest version \(found) is not supported (supported: \(supported.lowerBound)...\(supported.upperBound))."
        case let .payloadTooLarge(byteCount, limit):
            return "Session manifest size (\(byteCount) bytes) exceeds the \(limit)-byte limit."
        case let .malformedManifest(detail):
            return "Malformed session manifest: \(detail)"
        case let .invalidPath(detail):
            return "Invalid session path: \(detail)"
        case let .invalidTarget(detail):
            return "Invalid manifest publication target: \(detail)"
        case let .takeAlreadyOwned(path):
            return "Take directory '\(path)' is already owned by another active session."
        case let .ownerClosed(path):
            return "Take owner for '\(path)' is closed."
        case let .validationFailed(detail):
            return "Invalid session manifest: \(detail)"
        case let .ioFailed(operation, path, code):
            let reason = String(cString: strerror(code))
            return "Failed to \(operation) '\(path)': \(reason) (errno \(code))."
        }
    }
}

/// Shared monotonic host-clock contract expressed in integer nanoseconds.
///
/// Mapped sample timestamps (`CMTime`) enter this domain through a single normalization rule:
/// 1. Input must satisfy `TimelineTimeMath.isTimelineTime` (valid, finite numeric, positive timescale, epoch 0).
/// 2. Exact rational nanoseconds `(value * 1_000_000_000) / timescale` are computed in 128-bit integer arithmetic
///    and rounded to the nearest integer nanosecond with ties to even (IEEE-754 half-to-even).
/// 3. Absolute host-clock timestamps additionally require `value >= 0` prior to rounding so negative inputs
///    cannot silently round to `0`.
/// 4. Values outside signed 64-bit integer nanoseconds (`Int64`) are rejected as overflow.
///
/// All arithmetic after normalization uses checked `Int64` integer operations and rejects overflow.
public struct RecordClock: Codable, Equatable, Sendable {
    public static let nanosecondsPerSecond: Int64 = 1_000_000_000

    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        /// macOS host monotonic clock (`CMClockGetHostTimeClock()`).
        case hostMonotonic = "host-monotonic"
        /// Deterministic monotonic clock used by synthetic capture pipelines and tests.
        case syntheticMonotonic = "synthetic-monotonic"
    }

    public let kind: Kind
    /// Non-negative monotonic host-clock reading in nanoseconds defining take time `0`.
    public let originNanoseconds: Int64
    /// Optional non-negative monotonic host-clock reading in nanoseconds when recording stopped.
    public let endNanoseconds: Int64?

    public init(kind: Kind = .hostMonotonic, originNanoseconds: Int64, endNanoseconds: Int64? = nil) throws {
        self.kind = kind
        self.originNanoseconds = originNanoseconds
        self.endNanoseconds = endNanoseconds
        try validate()
    }

    public init(kind: Kind = .hostMonotonic, origin: CMTime, end: CMTime? = nil) throws {
        let normalizedOrigin = try Self.normalizeHostTimestamp(origin)
        let normalizedEnd = try end.map(Self.normalizeHostTimestamp)
        try self.init(kind: kind, originNanoseconds: normalizedOrigin, endNanoseconds: normalizedEnd)
    }

    /// Checked take duration (`endNanoseconds - originNanoseconds`) when `endNanoseconds` is present.
    public var durationNanoseconds: Int64? {
        guard let endNanoseconds else { return nil }
        return try? Self.offsetNanoseconds(from: originNanoseconds, to: endNanoseconds)
    }

    /// Normalizes a finite mapped `CMTime` to signed integer nanoseconds using exact 128-bit integer math
    /// rounded to nearest nanosecond with ties to even (half-to-even). Rejects invalid inputs and `Int64` overflow.
    public static func normalizeToNanoseconds(_ time: CMTime) throws -> Int64 {
        guard TimelineTimeMath.isTimelineTime(time) else {
            throw RecordSessionError.validationFailed(
                "Timestamp must be a finite numeric CMTime with a positive timescale and epoch 0."
            )
        }
        let isNegative = time.value < 0
        let magnitude = time.value.magnitude
        let scale = UInt64(time.timescale)
        let product = magnitude.multipliedFullWidth(by: UInt64(nanosecondsPerSecond))

        // If product.high >= scale, floor(product / scale) >= 2^64 > Int64.max.
        guard product.high < scale else {
            throw RecordSessionError.validationFailed("Timestamp overflows Int64 nanoseconds.")
        }

        let (quotient, remainder) = scale.dividingFullWidth(product)
        // scale <= Int32.max < 2^31 and remainder < scale, so remainder * 2 cannot overflow UInt64.
        let twiceRemainder = remainder * 2
        let roundUp: Bool
        if twiceRemainder > scale {
            roundUp = true
        } else if twiceRemainder < scale {
            roundUp = false
        } else {
            // Exact half-nanosecond tie: round to even.
            roundUp = (quotient & 1) == 1
        }

        let (roundedMagnitude, incrementOverflow) = quotient.addingReportingOverflow(roundUp ? 1 : 0)
        guard !incrementOverflow else {
            throw RecordSessionError.validationFailed("Rounded timestamp overflows Int64 nanoseconds.")
        }

        if isNegative {
            let maxNegativeMagnitude = UInt64(Int64.max) + 1
            guard roundedMagnitude <= maxNegativeMagnitude else {
                throw RecordSessionError.validationFailed("Negative timestamp underflows Int64 nanoseconds.")
            }
            if roundedMagnitude == maxNegativeMagnitude {
                return Int64.min
            }
            return -Int64(roundedMagnitude)
        }

        guard roundedMagnitude <= UInt64(Int64.max) else {
            throw RecordSessionError.validationFailed("Timestamp overflows Int64 nanoseconds.")
        }
        return Int64(roundedMagnitude)
    }

    /// Normalizes a non-negative monotonic host-clock timestamp (`CMTime`) to host-clock nanoseconds.
    /// Rejects negative inputs before rounding so negative sub-nanosecond values cannot round to `0`.
    public static func normalizeHostTimestamp(_ time: CMTime) throws -> Int64 {
        guard TimelineTimeMath.isTimelineTime(time) else {
            throw RecordSessionError.validationFailed(
                "Host timestamp must be a finite numeric CMTime with a positive timescale and epoch 0."
            )
        }
        guard time.value >= 0 else {
            throw RecordSessionError.validationFailed("Monotonic host timestamp must be non-negative.")
        }
        return try normalizeToNanoseconds(time)
    }

    /// Computes checked `time - origin` in integer nanoseconds, rejecting signed 64-bit overflow.
    public static func offsetNanoseconds(from origin: Int64, to time: Int64) throws -> Int64 {
        let (delta, overflow) = time.subtractingReportingOverflow(origin)
        guard !overflow else {
            throw RecordSessionError.validationFailed("Monotonic clock offset overflowed Int64 nanoseconds.")
        }
        return delta
    }

    /// Computes checked `base + delta` in integer nanoseconds, rejecting signed 64-bit overflow.
    public static func addNanoseconds(_ base: Int64, _ delta: Int64) throws -> Int64 {
        let (sum, overflow) = base.addingReportingOverflow(delta)
        guard !overflow else {
            throw RecordSessionError.validationFailed("Monotonic clock sum overflowed Int64 nanoseconds.")
        }
        return sum
    }

    public func validate() throws {
        guard originNanoseconds >= 0 else {
            throw RecordSessionError.validationFailed("Monotonic clock origin must be non-negative.")
        }
        if let endNanoseconds {
            guard endNanoseconds >= 0 else {
                throw RecordSessionError.validationFailed("Monotonic clock end time must be non-negative.")
            }
            guard endNanoseconds >= originNanoseconds else {
                throw RecordSessionError.validationFailed("Monotonic clock end time precedes the session origin.")
            }
            _ = try Self.offsetNanoseconds(from: originNanoseconds, to: endNanoseconds)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, originNanoseconds, endNanoseconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let originNanoseconds = try container.decode(Int64.self, forKey: .originNanoseconds)
        let endNanoseconds = try container.decodeIfPresent(Int64.self, forKey: .endNanoseconds)
        try self.init(kind: kind, originNanoseconds: originNanoseconds, endNanoseconds: endNanoseconds)
    }
}

/// Capture stream slot in a take.
public enum RecordStreamKind: String, Codable, CaseIterable, Hashable, Sendable {
    case camera
    case microphone
    case screen

    public var defaultFileName: String {
        switch self {
        case .camera: "camera.mov"
        case .microphone: "voice.wav"
        case .screen: "screen.mov"
        }
    }
}

/// Lifecycle state of a recorded take.
public enum RecordTakeStatus: String, Codable, CaseIterable, Hashable, Sendable {
    /// Take is actively recording or was left unfinished before finalization.
    case inProgress = "in-progress"
    /// Take stopped cleanly and every configured stream declared a finalized writer outcome.
    case completed
    /// Take stopped early or lost one or more streams during capture.
    case interrupted
    /// An unfinished take was inspected and partially recovered without fabricating missing files.
    case partiallyRecovered = "partially-recovered"
    /// Take failed without producing a completed or recovered capture.
    case failed
}

/// Lifecycle state of an individual stream within a take.
public enum RecordStreamStatus: String, Codable, CaseIterable, Hashable, Sendable {
    /// Stream was configured and has not yet received a first sample.
    case pending
    /// Stream is actively receiving and writing samples in an unfinished take.
    case recording
    /// Stream received samples and its writer finished cleanly.
    case completed
    /// Stream never received a first sample; no file or sample offset exists.
    case missingFirstSample = "missing-first-sample"
    /// Stream suffered device loss or a capture/writer fault.
    case interrupted
    /// Stream retained salvageable media after an unfinished take was recovered.
    case partiallyRecovered = "partially-recovered"
    /// Stream failed to initialize, capture, or recover.
    case failed
}

/// Declared writer outcome recorded in the manifest for a stream's local media file.
///
/// This records only what the capture writer reported. It never proves that the file is currently
/// present/readable on disk or codec-level playable.
public enum RecordWriterOutcome: String, Codable, CaseIterable, Hashable, Sendable {
    /// Writer reported finishing cleanly and writing `fileName`.
    case finalized
    /// Writer opened or wrote `fileName` without completing finalization.
    case unfinalized
    /// No media file was created or retained (`fileName` must be `nil`).
    case absent
}

/// Structured cause for stream or take interruption, failure, or recovery.
public enum RecordInterruptionReason: String, Codable, CaseIterable, Hashable, Sendable {
    case deviceDisconnected = "device-disconnected"
    case permissionRevoked = "permission-revoked"
    case diskSpaceLow = "disk-space-low"
    case writerFailed = "writer-failed"
    case captureError = "capture-error"
    case targetClosed = "target-closed"
    case systemSleep = "system-sleep"
    case processTerminated = "process-terminated"
    case userCancelled = "user-cancelled"
    case unknown
}

/// Interruption or recovery metadata anchored on the shared monotonic host clock when known.
public struct RecordInterruption: Codable, Equatable, Sendable {
    public let reason: RecordInterruptionReason
    public let clockNanoseconds: Int64?
    public let offsetNanoseconds: Int64?
    public let detail: String?

    public init(reason: RecordInterruptionReason, clockNanoseconds: Int64? = nil,
                offsetNanoseconds: Int64? = nil, detail: String? = nil) {
        self.reason = reason
        self.clockNanoseconds = clockNanoseconds
        self.offsetNanoseconds = offsetNanoseconds
        self.detail = detail
    }

    public init(reason: RecordInterruptionReason, at clockNanoseconds: Int64,
                relativeTo originNanoseconds: Int64, detail: String? = nil) throws {
        guard clockNanoseconds >= 0 else {
            throw RecordSessionError.validationFailed("Interruption clock timestamp must be non-negative.")
        }
        guard originNanoseconds >= 0 else {
            throw RecordSessionError.validationFailed("Monotonic clock origin must be non-negative.")
        }
        self.reason = reason
        self.clockNanoseconds = clockNanoseconds
        self.offsetNanoseconds = try RecordClock.offsetNanoseconds(from: originNanoseconds, to: clockNanoseconds)
        self.detail = detail
    }
}

public enum RecordContainerFormat: String, Codable, CaseIterable, Hashable, Sendable {
    case mov
    case wav
}

public enum RecordVideoCodec: String, Codable, CaseIterable, Hashable, Sendable {
    case hevc
    case h264
    case proRes = "prores"
}

public enum RecordColorSpace: String, Codable, CaseIterable, Hashable, Sendable {
    case deviceNative = "device-native"
    case sRGB = "srgb"
}

/// Video writer metadata recorded for camera or screen streams.
public struct RecordVideoMetadata: Codable, Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let nominalFrameRate: Double?
    public let codec: RecordVideoCodec?
    public let colorSpace: RecordColorSpace?
    public let rotationDegrees: Int?
    /// Explicit NCLC color primaries tag written to the container (for example `ITU_R_709_2`, `P3_D65`, `ITU_R_2020`).
    public let colorPrimaries: String?
    /// Explicit NCLC transfer function tag written to the container (for example `ITU_R_709_2`, `IEC_sRGB`, `ITU_R_2100_HLG`).
    public let transferFunction: String?
    /// Explicit NCLC YCbCr matrix tag written to the container (for example `ITU_R_709_2`, `ITU_R_2020`).
    public let yCbCrMatrix: String?
    /// Encoded video bit depth (for example `8` or `10`).
    public let bitDepth: Int?

    public init(width: Int, height: Int, nominalFrameRate: Double? = nil,
                codec: RecordVideoCodec? = nil, colorSpace: RecordColorSpace? = nil,
                rotationDegrees: Int? = nil,
                colorPrimaries: String? = nil,
                transferFunction: String? = nil,
                yCbCrMatrix: String? = nil,
                bitDepth: Int? = nil) {
        self.width = width
        self.height = height
        self.nominalFrameRate = nominalFrameRate
        self.codec = codec
        self.colorSpace = colorSpace
        self.rotationDegrees = rotationDegrees
        self.colorPrimaries = colorPrimaries
        self.transferFunction = transferFunction
        self.yCbCrMatrix = yCbCrMatrix
        self.bitDepth = bitDepth
    }
}

/// Semantic origin of an audio track, whether standalone or embedded in a video container.
public enum RecordAudioContent: String, Codable, CaseIterable, Hashable, Sendable {
    case microphone
    case systemAudio = "system-audio"
}

public enum RecordAudioCodec: String, Codable, CaseIterable, Hashable, Sendable {
    case pcm
    case aac
}

/// Audio track writer metadata for a standalone microphone file or embedded camera/screen audio.
/// Duplicate-audio provenance (`duplicateOf`) is preserved as declarative metadata without automatic suppression.
public struct RecordAudioMetadata: Codable, Equatable, Sendable {
    public let content: RecordAudioContent
    public let codec: RecordAudioCodec?
    public let sampleRate: Double?
    public let channels: Int?
    /// Stream kind whose audio this track duplicates (for example `.microphone` when `camera.mov`
    /// carries AAC microphone audio alongside standalone `voice.wav`).
    public let duplicateOf: RecordStreamKind?

    public init(content: RecordAudioContent, codec: RecordAudioCodec? = nil,
                sampleRate: Double? = nil, channels: Int? = nil,
                duplicateOf: RecordStreamKind? = nil) {
        self.content = content
        self.codec = codec
        self.sampleRate = sampleRate
        self.channels = channels
        self.duplicateOf = duplicateOf
    }
}

/// Informational capture source provenance.
public struct RecordDeviceMetadata: Codable, Equatable, Sendable {
    public enum ScreenTargetKind: String, Codable, CaseIterable, Hashable, Sendable {
        case display
        case window
        case application
    }

    public let deviceID: String?
    public let displayName: String?
    public let screenTargetKind: ScreenTargetKind?

    public init(deviceID: String? = nil, displayName: String? = nil,
                screenTargetKind: ScreenTargetKind? = nil) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.screenTargetKind = screenTargetKind
    }
}

/// Monotonic host-clock timing metadata in nanoseconds for a single stream relative to `clock.originNanoseconds`.
public struct RecordStreamTiming: Codable, Equatable, Sendable {
    /// First written sample's normalized presentation time on the monotonic host clock, or `nil` if never received.
    public let firstSampleNanoseconds: Int64?
    /// Last written sample's normalized presentation time on the monotonic host clock, when known.
    public let lastSampleNanoseconds: Int64?
    /// Checked offset `firstSampleNanoseconds - clock.originNanoseconds`, or `nil` when no first sample arrived.
    public let startOffsetNanoseconds: Int64?
    /// Written media duration in nanoseconds on the monotonic host clock, when known.
    public let durationNanoseconds: Int64?
    /// Whether frames arrive at irregular intervals (for example change-driven screen capture).
    public let isVariableFrameRate: Bool
    /// Measured source-to-host clock drift in parts per million, when observed.
    public let clockDriftPPM: Double?
    /// Measured source-to-host clock rate ratio (`hostDelta / sourceDelta`), when observed.
    public let clockRateRatio: Double?
    /// Number of video frames dropped due to encoder/disk backpressure, omitted when zero.
    public let droppedVideoFrameCount: Int?

    public static func missingFirstSample(
        isVariableFrameRate: Bool = false,
        clockDriftPPM: Double? = nil,
        clockRateRatio: Double? = nil,
        droppedVideoFrameCount: Int? = nil
    ) -> Self {
        Self(firstSampleNanoseconds: nil, lastSampleNanoseconds: nil, startOffsetNanoseconds: nil,
             durationNanoseconds: nil, isVariableFrameRate: isVariableFrameRate,
             clockDriftPPM: clockDriftPPM, clockRateRatio: clockRateRatio,
             droppedVideoFrameCount: droppedVideoFrameCount)
    }

    public init(firstSampleNanoseconds: Int64?, lastSampleNanoseconds: Int64? = nil,
                startOffsetNanoseconds: Int64?, durationNanoseconds: Int64? = nil,
                isVariableFrameRate: Bool = false,
                clockDriftPPM: Double? = nil,
                clockRateRatio: Double? = nil,
                droppedVideoFrameCount: Int? = nil) {
        self.firstSampleNanoseconds = firstSampleNanoseconds
        self.lastSampleNanoseconds = lastSampleNanoseconds
        self.startOffsetNanoseconds = startOffsetNanoseconds
        self.durationNanoseconds = durationNanoseconds
        self.isVariableFrameRate = isVariableFrameRate
        self.clockDriftPPM = clockDriftPPM
        self.clockRateRatio = clockRateRatio
        self.droppedVideoFrameCount = droppedVideoFrameCount
    }

    public init(firstSampleNanoseconds: Int64?, lastSampleNanoseconds: Int64? = nil,
                relativeTo originNanoseconds: Int64, durationNanoseconds: Int64? = nil,
                isVariableFrameRate: Bool = false,
                clockDriftPPM: Double? = nil,
                clockRateRatio: Double? = nil,
                droppedVideoFrameCount: Int? = nil) throws {
        guard originNanoseconds >= 0 else {
            throw RecordSessionError.validationFailed("Monotonic clock origin must be non-negative.")
        }
        self.firstSampleNanoseconds = firstSampleNanoseconds
        self.lastSampleNanoseconds = lastSampleNanoseconds
        if let firstSampleNanoseconds {
            guard firstSampleNanoseconds >= 0 else {
                throw RecordSessionError.validationFailed("Stream firstSampleNanoseconds must be non-negative.")
            }
            self.startOffsetNanoseconds = try RecordClock.offsetNanoseconds(
                from: originNanoseconds,
                to: firstSampleNanoseconds
            )
        } else {
            self.startOffsetNanoseconds = nil
        }
        self.durationNanoseconds = durationNanoseconds
        self.isVariableFrameRate = isVariableFrameRate
        self.clockDriftPPM = clockDriftPPM
        self.clockRateRatio = clockRateRatio
        self.droppedVideoFrameCount = droppedVideoFrameCount
    }

    /// Normalizes mapped sample `CMTime` values via `RecordClock.normalizeHostTimestamp` and computes
    /// `startOffsetNanoseconds` with checked integer subtraction.
    public init(firstSampleTime: CMTime?, lastSampleTime: CMTime? = nil,
                relativeTo originNanoseconds: Int64, duration: CMTime? = nil,
                isVariableFrameRate: Bool = false,
                clockDriftPPM: Double? = nil,
                clockRateRatio: Double? = nil,
                droppedVideoFrameCount: Int? = nil) throws {
        let first = try firstSampleTime.map(RecordClock.normalizeHostTimestamp)
        let last = try lastSampleTime.map(RecordClock.normalizeHostTimestamp)
        let normalizedDuration = try duration.map(RecordClock.normalizeHostTimestamp)
        try self.init(
            firstSampleNanoseconds: first,
            lastSampleNanoseconds: last,
            relativeTo: originNanoseconds,
            durationNanoseconds: normalizedDuration,
            isVariableFrameRate: isVariableFrameRate,
            clockDriftPPM: clockDriftPPM,
            clockRateRatio: clockRateRatio,
            droppedVideoFrameCount: droppedVideoFrameCount
        )
    }
}

/// One recorded stream entry (camera, microphone, or screen) inside `session.json`.
public struct RecordStream: Codable, Equatable, Sendable {
    public let kind: RecordStreamKind
    public let status: RecordStreamStatus
    public let writerOutcome: RecordWriterOutcome
    /// Safe single-component local filename inside the take directory, or `nil` when `writerOutcome == .absent`.
    public let fileName: String?
    public let container: RecordContainerFormat?
    public let isFragmented: Bool
    public let timing: RecordStreamTiming
    public let video: RecordVideoMetadata?
    public let audio: RecordAudioMetadata?
    public let sourceDevice: RecordDeviceMetadata?
    public let interruption: RecordInterruption?
    /// Interruption metadata for an embedded audio track that faulted while the parent video stream survived.
    public let embeddedAudioInterruption: RecordInterruption?

    public init(kind: RecordStreamKind, status: RecordStreamStatus,
                writerOutcome: RecordWriterOutcome, fileName: String? = nil,
                container: RecordContainerFormat? = nil, isFragmented: Bool = false,
                timing: RecordStreamTiming, video: RecordVideoMetadata? = nil,
                audio: RecordAudioMetadata? = nil, sourceDevice: RecordDeviceMetadata? = nil,
                interruption: RecordInterruption? = nil,
                embeddedAudioInterruption: RecordInterruption? = nil) {
        self.kind = kind
        self.status = status
        self.writerOutcome = writerOutcome
        self.fileName = fileName
        self.container = container
        self.isFragmented = isFragmented
        self.timing = timing
        self.video = video
        self.audio = audio
        self.sourceDevice = sourceDevice
        self.interruption = interruption
        self.embeddedAudioInterruption = embeddedAudioInterruption
    }
}

/// Separate optional stream entries for camera, microphone, and screen capture.
/// Any non-empty subset is valid; camera and microphone do not need to be combined.
public struct RecordStreams: Codable, Equatable, Sendable {
    public var camera: RecordStream?
    public var microphone: RecordStream?
    public var screen: RecordStream?

    public init(camera: RecordStream? = nil, microphone: RecordStream? = nil, screen: RecordStream? = nil) {
        self.camera = camera
        self.microphone = microphone
        self.screen = screen
    }

    public subscript(kind: RecordStreamKind) -> RecordStream? {
        get {
            switch kind {
            case .camera: camera
            case .microphone: microphone
            case .screen: screen
            }
        }
        set {
            switch kind {
            case .camera: camera = newValue
            case .microphone: microphone = newValue
            case .screen: screen = newValue
            }
        }
    }

    /// Configured streams in canonical order (`camera`, `screen`, `microphone`).
    public var all: [RecordStream] {
        [camera, screen, microphone].compactMap { $0 }
    }

    public var isEmpty: Bool {
        camera == nil && microphone == nil && screen == nil
    }
}

/// Independently observed regular, readable file inside an anchored take directory.
public struct RecordObservedRegularFile: Equatable, Sendable {
    public let fileName: String
    public let byteCount: Int64

    public init(fileName: String, byteCount: Int64) {
        self.fileName = fileName
        self.byteCount = byteCount
    }
}

/// Reason a filesystem target inside a take directory was refused.
public enum RecordRejectedFileTarget: Equatable, Sendable {
    /// Entry is a symbolic link (live or dangling).
    case symlink
    /// Entry is not a regular file (directory, FIFO, socket, or device).
    case nonRegularFile
    /// Declared filename violates safe single-component local filename rules.
    case invalidFileName
}

/// Independent filesystem observation for a stream's declared local filename inside the take directory.
/// Observing a regular readable file never establishes codec-level playability.
public enum RecordFileObservation: Equatable, Sendable {
    case noDeclaredFile
    case missing
    case regularReadable(RecordObservedRegularFile)
    case rejectedTarget(RecordRejectedFileTarget)
    case unreadable(errno: Int32)
}

/// Independent codec/container playability determination.
/// Never inferred from the manifest alone or from filesystem readability alone.
public enum RecordCodecPlayability: Equatable, Sendable {
    case unverified
    case playable
    case unplayable(String)
}

/// Combined manifest declaration, independent disk observation, and codec-level playability for one stream.
public struct RecordStreamInspection: Equatable, Sendable {
    public let stream: RecordStream
    public let fileObservation: RecordFileObservation
    public let codecPlayability: RecordCodecPlayability

    public var hasReadableRegularFile: Bool {
        if case .regularReadable = fileObservation {
            return true
        }
        return false
    }

    /// True only when an independent codec verifier confirmed playability on an observed non-empty regular file.
    public var isVerifiedPlayable: Bool {
        codecPlayability == .playable
    }
}

/// Result of inspecting a take directory anchored to its open directory descriptor.
public struct RecordTakeInspection: Equatable, Sendable {
    public let session: RecordSession
    public let streams: [RecordStreamInspection]

    public subscript(kind: RecordStreamKind) -> RecordStreamInspection? {
        streams.first { $0.stream.kind == kind }
    }
}

/// Validation for safe single-component local filenames inside a take directory.
public enum RecordSessionPath {
    /// Validates a safe single-component local media filename inside a take directory.
    /// Rejects empty/padded names, control characters, path separators (`/` or `\`), colons,
    /// leading dots (`.`, `..`, hidden/temp names), and collisions with `session.json`.
    @discardableResult
    public static func validateLocalFileName(_ fileName: String) throws -> String {
        guard !fileName.isEmpty,
              fileName.trimmingCharacters(in: .whitespacesAndNewlines) == fileName else {
            throw RecordSessionError.invalidPath("Local media filename must be non-empty without surrounding whitespace.")
        }
        guard !containsControlCharacters(fileName) else {
            throw RecordSessionError.invalidPath("Local media filename '\(fileName)' contains control characters.")
        }
        guard !fileName.hasPrefix(".") else {
            throw RecordSessionError.invalidPath("Local media filename '\(fileName)' must not start with '.'.")
        }
        guard !fileName.contains("/"), !fileName.contains("\\"), !fileName.contains(":") else {
            throw RecordSessionError.invalidPath("Local media filename '\(fileName)' must be a single safe filename.")
        }
        if fileName.lowercased() == RecordSession.manifestFileName {
            throw RecordSessionError.invalidPath(
                "Local media filename must not collide with '\(RecordSession.manifestFileName)'."
            )
        }
        return fileName
    }

    fileprivate static func containsControlCharacters(_ string: String) -> Bool {
        string.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
        }
    }
}

/// Session folder and monotonic take folder naming (`<Name> YYYY-MM-DD/Take N`).
public enum RecordTakeNaming {
    public static let defaultSessionName = "Recording"

    /// Sanitizes a user-provided session name into a safe single folder name component.
    public static func sanitizedSessionName(_ raw: String) -> String {
        let replaced = raw.unicodeScalars.map { scalar -> Character in
            if scalar.value < 0x20 || scalar.value == 0x7F
                || scalar == "/" || scalar == "\\" || scalar == ":" {
                return " "
            }
            return Character(scalar)
        }
        let collapsed = String(replaced)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let stripped = String(collapsed.drop(while: { $0 == "." }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? defaultSessionName : stripped
    }

    /// Builds `<Sanitized Name> YYYY-MM-DD` using Gregorian calendar dates in the requested time zone.
    public static func sessionFolderName(name: String, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        let dateString = String(format: "%04d-%02d-%02d", year, month, day)
        return "\(sanitizedSessionName(name)) \(dateString)"
    }

    /// Formats a 1-based take number as `"Take N"`.
    public static func takeFolderName(for takeNumber: Int) throws -> String {
        guard takeNumber >= 1 else {
            throw RecordSessionError.validationFailed("Take number must be at least 1, got \(takeNumber).")
        }
        return "Take \(takeNumber)"
    }

    /// Parses `"Take N"` (case-insensitive prefix, strict positive integer without leading zeros).
    public static func takeNumber(from folderName: String) -> Int? {
        let lowercased = folderName.lowercased()
        let prefix = "take "
        guard lowercased.hasPrefix(prefix) else { return nil }
        let suffix = lowercased.dropFirst(prefix.count)
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard suffix.first != "0" else { return nil }
        guard let number = Int(suffix), number >= 1 else { return nil }
        return number
    }
}

/// External media attachment (background or content file) persisted in a Capture take manifest.
public struct RecordSessionAttachment: Codable, Equatable, Hashable, Sendable {
    public let role: RecordAttachmentRole
    public let index: Int
    public let originalPath: String
    /// Relative path inside the take directory when copied (e.g. `"attachments/beach.mp4"`), or `nil`.
    public let copiedFileName: String?
    /// Per-file error recorded if copying into the take folder failed, without failing the take.
    public let copyError: String?

    public init(
        role: RecordAttachmentRole,
        index: Int,
        originalPath: String,
        copiedFileName: String? = nil,
        copyError: String? = nil
    ) {
        self.role = role
        self.index = index
        self.originalPath = originalPath
        self.copiedFileName = copiedFileName
        self.copyError = copyError
    }
}

/// Kind of live cue recorded during a Capture take.
public enum RecordCueKind: Codable, Hashable, Sendable {
    case mark
    case layout(number: Int)
    case focusNext
    case contentStart(index: Int)
    case redoFromHere

    private enum CodingKeys: String, CodingKey {
        case kind
        case number
        case index
    }

    private enum KindTag: String, Codable {
        case mark
        case layout
        case focusNext = "focus-next"
        case contentStart = "content-start"
        case redoFromHere = "redo-from-here"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let tag = try container.decode(KindTag.self, forKey: .kind)
        switch tag {
        case .mark:
            self = .mark
        case .layout:
            let number = try container.decode(Int.self, forKey: .number)
            self = .layout(number: number)
        case .focusNext:
            self = .focusNext
        case .contentStart:
            let index = try container.decode(Int.self, forKey: .index)
            self = .contentStart(index: index)
        case .redoFromHere:
            self = .redoFromHere
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .mark:
            try container.encode(KindTag.mark, forKey: .kind)
        case let .layout(number):
            try container.encode(KindTag.layout, forKey: .kind)
            try container.encode(number, forKey: .number)
        case .focusNext:
            try container.encode(KindTag.focusNext, forKey: .kind)
        case let .contentStart(index):
            try container.encode(KindTag.contentStart, forKey: .kind)
            try container.encode(index, forKey: .index)
        case .redoFromHere:
            try container.encode(KindTag.redoFromHere, forKey: .kind)
        }
    }
}

/// Live cue stamped on the take's shared monotonic host clock.
public struct RecordCue: Codable, Equatable, Hashable, Sendable {
    public let kind: RecordCueKind
    public let clockNanoseconds: Int64

    public init(kind: RecordCueKind, clockNanoseconds: Int64) {
        self.kind = kind
        self.clockNanoseconds = clockNanoseconds
    }
}

/// Lean `session.json` manifest contract for Capture take identity, monotonic host-clock nanoseconds,
/// optional camera/microphone/screen writer metadata, layout, attachments, cues, and checkpoint/recovery state.
public struct RecordSession: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public static let supportedVersions = 1...currentVersion
    public static let manifestFileName = "session.json"
    public static let maxManifestBytes = 1024 * 1024

    public let version: Int
    public let id: UUID
    public let name: String
    public let takeNumber: Int
    /// Optional informational wall-clock creation timestamp encoded canonically as whole-second UTC
    /// ISO-8601 (`YYYY-MM-DDTHH:MM:SSZ`), independent of caller encoder/decoder date strategies.
    /// Never used for stream sync or timing offsets.
    public let createdAt: Date?
    public let status: RecordTakeStatus
    public let clock: RecordClock
    public let streams: RecordStreams
    public let interruption: RecordInterruption?
    /// Chosen starting Composite layout identifier, if specified.
    public let layoutID: String?
    /// External background and content media attached to the take.
    public let attachments: [RecordSessionAttachment]
    /// Live cues logged on the shared monotonic host clock during recording.
    public let cues: [RecordCue]
    /// Optional safe single-component local filename for a sidecar pointer telemetry log inside the take directory.
    public let pointerLogFileName: String?

    public init(version: Int = RecordSession.currentVersion,
                id: UUID = UUID(),
                name: String,
                takeNumber: Int,
                createdAt: Date? = nil,
                status: RecordTakeStatus,
                clock: RecordClock,
                streams: RecordStreams,
                interruption: RecordInterruption? = nil,
                layoutID: String? = nil,
                attachments: [RecordSessionAttachment] = [],
                cues: [RecordCue] = [],
                pointerLogFileName: String? = nil) throws {
        self.version = version
        self.id = id
        self.name = name
        self.takeNumber = takeNumber
        self.createdAt = try createdAt.map(Self.normalizeCreatedAt)
        self.status = status
        self.clock = clock
        self.streams = streams
        self.interruption = interruption
        self.layoutID = layoutID
        self.attachments = attachments
        self.cues = cues
        self.pointerLogFileName = pointerLogFileName
        try validate()
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, name, takeNumber, createdAt, status, clock, streams, interruption
        case layoutID, attachments, cues, pointerLogFileName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard Self.supportedVersions.contains(version) else {
            throw RecordSessionError.unsupportedVersion(found: version, supported: Self.supportedVersions)
        }
        self.version = version
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        takeNumber = try container.decode(Int.self, forKey: .takeNumber)
        if let rawDate = try container.decodeIfPresent(String.self, forKey: .createdAt) {
            createdAt = try Self.parseCanonicalUTCDate(rawDate)
        } else {
            createdAt = nil
        }
        status = try container.decode(RecordTakeStatus.self, forKey: .status)
        clock = try container.decode(RecordClock.self, forKey: .clock)
        streams = try container.decode(RecordStreams.self, forKey: .streams)
        interruption = try container.decodeIfPresent(RecordInterruption.self, forKey: .interruption)
        layoutID = try container.decodeIfPresent(String.self, forKey: .layoutID)
        attachments = try container.decodeIfPresent([RecordSessionAttachment].self, forKey: .attachments) ?? []
        cues = try container.decodeIfPresent([RecordCue].self, forKey: .cues) ?? []
        pointerLogFileName = try container.decodeIfPresent(String.self, forKey: .pointerLogFileName)
        try validate()
    }

    public func encode(to encoder: Encoder) throws {
        try validate()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(takeNumber, forKey: .takeNumber)
        if let createdAt {
            try container.encode(Self.formatCanonicalUTCDate(createdAt), forKey: .createdAt)
        }
        try container.encode(status, forKey: .status)
        try container.encode(clock, forKey: .clock)
        try container.encode(streams, forKey: .streams)
        try container.encodeIfPresent(interruption, forKey: .interruption)
        try container.encodeIfPresent(layoutID, forKey: .layoutID)
        if version >= 2 || !attachments.isEmpty {
            try container.encode(attachments, forKey: .attachments)
        }
        if version >= 2 || !cues.isEmpty {
            try container.encode(cues, forKey: .cues)
        }
        try container.encodeIfPresent(pointerLogFileName, forKey: .pointerLogFileName)
    }

    // MARK: - Validation

    public func validate() throws {
        guard Self.supportedVersions.contains(version) else {
            throw RecordSessionError.unsupportedVersion(found: version, supported: Self.supportedVersions)
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !RecordSessionPath.containsControlCharacters(name) else {
            throw RecordSessionError.validationFailed("Session name must be non-empty without control characters.")
        }
        guard takeNumber >= 1 else {
            throw RecordSessionError.validationFailed("Take number must be at least 1, got \(takeNumber).")
        }
        if let createdAt {
            let normalized = try Self.normalizeCreatedAt(createdAt)
            guard normalized == createdAt else {
                throw RecordSessionError.validationFailed("Session createdAt must be normalized to whole seconds.")
            }
        }
        try clock.validate()

        if let interruption {
            try validateInterruption(interruption, context: "session")
        }
        if let layoutID {
            guard !layoutID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !RecordSessionPath.containsControlCharacters(layoutID) else {
                throw RecordSessionError.validationFailed("Session layoutID must be non-empty without control characters.")
            }
        }
        try validateAttachments()
        try validateCues()
        guard !streams.isEmpty else {
            throw RecordSessionError.validationFailed(
                "A capture session must configure at least one stream (camera, microphone, or screen)."
            )
        }

        // Take-level clock and interruption consistency.
        switch status {
        case .inProgress:
            guard clock.endNanoseconds == nil else {
                throw RecordSessionError.validationFailed("An in-progress take must not record a stop clock time.")
            }
            guard interruption == nil else {
                throw RecordSessionError.validationFailed("An in-progress take must not carry a take-level interruption.")
            }
        case .completed:
            guard clock.endNanoseconds != nil else {
                throw RecordSessionError.validationFailed("A completed take must record clock.endNanoseconds.")
            }
            guard interruption == nil else {
                throw RecordSessionError.validationFailed("A completed take must not carry a take-level interruption.")
            }
        case .interrupted:
            guard clock.endNanoseconds != nil else {
                throw RecordSessionError.validationFailed("An interrupted take must record clock.endNanoseconds.")
            }
        case .partiallyRecovered:
            guard interruption != nil else {
                throw RecordSessionError.validationFailed(
                    "A partially recovered take must record a take-level interruption explaining recovery."
                )
            }
        case .failed:
            break
        }

        var localFileNames: Set<String> = []
        if let pointerLogFileName {
            let validatedPointerLog = try RecordSessionPath.validateLocalFileName(pointerLogFileName)
            try reserveLocalFileName(validatedPointerLog, in: &localFileNames)
        }
        let configuredSlots: [(RecordStreamKind, RecordStream?)] = [
            (.camera, streams.camera),
            (.microphone, streams.microphone),
            (.screen, streams.screen),
        ]
        for (expectedKind, maybeStream) in configuredSlots {
            guard let stream = maybeStream else { continue }
            try validateStream(stream, expectedKind: expectedKind, localFileNames: &localFileNames)
        }

        // Cross-stream take-level invariants.
        let allStreams = streams.all
        switch status {
        case .inProgress:
            let hasActiveStream = allStreams.contains { $0.status == .pending || $0.status == .recording }
            guard hasActiveStream else {
                throw RecordSessionError.validationFailed(
                    "An in-progress take must have at least one pending or recording stream."
                )
            }
        case .completed:
            break
        case .interrupted:
            let hasStreamFault = allStreams.contains { stream in
                stream.status == .interrupted
                    || stream.status == .missingFirstSample
                    || stream.status == .failed
                    || stream.embeddedAudioInterruption != nil
            }
            guard interruption != nil || hasStreamFault else {
                throw RecordSessionError.validationFailed(
                    "An interrupted take must record either a take-level interruption or an interrupted/missing/failed stream."
                )
            }
        case .partiallyRecovered:
            let hasRetainedFile = allStreams.contains { stream in
                stream.writerOutcome != .absent
                    && stream.fileName != nil
                    && stream.timing.firstSampleNanoseconds != nil
            }
            guard hasRetainedFile else {
                throw RecordSessionError.validationFailed(
                    "A partially recovered take must retain at least one stream with a file and first sample; use 'failed' otherwise."
                )
            }
            let hasNonCompletedStream = allStreams.contains { $0.status != .completed }
            guard hasNonCompletedStream else {
                throw RecordSessionError.validationFailed(
                    "A partially recovered take cannot have every stream marked completed."
                )
            }
        case .failed:
            break
        }
    }

    private func validateStream(_ stream: RecordStream, expectedKind: RecordStreamKind,
                                localFileNames: inout Set<String>) throws {
        guard stream.kind == expectedKind else {
            throw RecordSessionError.validationFailed(
                "Stream slot '\(expectedKind.rawValue)' holds mismatched kind '\(stream.kind.rawValue)'."
            )
        }

        // Writer outcome & safe local filename invariants.
        switch stream.writerOutcome {
        case .absent:
            guard stream.fileName == nil else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' with absent writer outcome must not declare a fileName."
                )
            }
        case .finalized, .unfinalized:
            guard let fileName = stream.fileName else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' with writer outcome '\(stream.writerOutcome.rawValue)' requires a fileName."
                )
            }
            let validated = try RecordSessionPath.validateLocalFileName(fileName)
            try reserveLocalFileName(validated, in: &localFileNames)
        }

        // Monotonic host-clock timing invariants (all checked integer arithmetic).
        if let firstSample = stream.timing.firstSampleNanoseconds {
            guard firstSample >= 0 else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' firstSampleNanoseconds must be non-negative."
                )
            }
            if let endNanoseconds = clock.endNanoseconds {
                guard firstSample <= endNanoseconds else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' firstSampleNanoseconds exceeds clock.endNanoseconds."
                    )
                }
            }
            guard let startOffset = stream.timing.startOffsetNanoseconds else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' has firstSampleNanoseconds and must record startOffsetNanoseconds."
                )
            }
            let expectedOffset = try RecordClock.offsetNanoseconds(from: clock.originNanoseconds, to: firstSample)
            guard expectedOffset == startOffset else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' startOffsetNanoseconds does not match firstSampleNanoseconds - clock.originNanoseconds."
                )
            }
            if let lastSample = stream.timing.lastSampleNanoseconds {
                guard lastSample >= firstSample else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' lastSampleNanoseconds precedes firstSampleNanoseconds."
                    )
                }
                if let endNanoseconds = clock.endNanoseconds {
                    guard lastSample <= endNanoseconds else {
                        throw RecordSessionError.validationFailed(
                            "Stream '\(expectedKind.rawValue)' lastSampleNanoseconds exceeds clock.endNanoseconds."
                        )
                    }
                }
                if let duration = stream.timing.durationNanoseconds {
                    guard duration >= 0 else {
                        throw RecordSessionError.validationFailed(
                            "Stream '\(expectedKind.rawValue)' durationNanoseconds must be non-negative."
                        )
                    }
                    let observedSpan = try RecordClock.offsetNanoseconds(from: firstSample, to: lastSample)
                    guard duration >= observedSpan else {
                        throw RecordSessionError.validationFailed(
                            "Stream '\(expectedKind.rawValue)' durationNanoseconds is shorter than lastSampleNanoseconds - firstSampleNanoseconds."
                        )
                    }
                }
            } else if let duration = stream.timing.durationNanoseconds {
                guard duration >= 0 else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' durationNanoseconds must be non-negative."
                    )
                }
            }
        } else {
            guard stream.timing.startOffsetNanoseconds == nil,
                  stream.timing.lastSampleNanoseconds == nil,
                  stream.timing.durationNanoseconds == nil else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' without firstSampleNanoseconds must not record startOffsetNanoseconds, lastSampleNanoseconds, or durationNanoseconds."
                )
            }
            guard stream.writerOutcome != .finalized else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' without firstSampleNanoseconds cannot declare a finalized writer outcome."
                )
            }
        }

        if let ppm = stream.timing.clockDriftPPM {
            guard ppm.isFinite else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' clockDriftPPM must be finite."
                )
            }
        }
        if let ratio = stream.timing.clockRateRatio {
            guard ratio.isFinite, ratio > 0 else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' clockRateRatio must be finite and positive."
                )
            }
        }
        if let dropped = stream.timing.droppedVideoFrameCount {
            guard dropped >= 0 else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' droppedVideoFrameCount must be non-negative."
                )
            }
        }

        if let streamInterruption = stream.interruption {
            try validateInterruption(streamInterruption, context: "stream '\(expectedKind.rawValue)'")
        }
        if let embeddedAudioInterruption = stream.embeddedAudioInterruption {
            guard expectedKind != .microphone else {
                throw RecordSessionError.validationFailed(
                    "Standalone microphone stream must not carry embeddedAudioInterruption."
                )
            }
            try validateInterruption(embeddedAudioInterruption, context: "stream '\(expectedKind.rawValue)' embedded audio")
        }

        // Per-stream lifecycle invariants.
        switch stream.status {
        case .pending:
            guard stream.timing.firstSampleNanoseconds == nil,
                  stream.writerOutcome == .absent,
                  stream.fileName == nil,
                  stream.interruption == nil else {
                throw RecordSessionError.validationFailed(
                    "Pending stream '\(expectedKind.rawValue)' must have no samples, absent writer outcome, and no interruption."
                )
            }
        case .recording:
            guard stream.writerOutcome == .unfinalized,
                  stream.fileName != nil,
                  stream.timing.firstSampleNanoseconds != nil,
                  stream.interruption == nil else {
                throw RecordSessionError.validationFailed(
                    "Recording stream '\(expectedKind.rawValue)' requires an unfinalized file, firstSampleNanoseconds, and no interruption."
                )
            }
        case .completed:
            guard stream.writerOutcome == .finalized,
                  stream.fileName != nil,
                  stream.timing.firstSampleNanoseconds != nil,
                  stream.interruption == nil else {
                throw RecordSessionError.validationFailed(
                    "Completed stream '\(expectedKind.rawValue)' requires a finalized writer outcome, firstSampleNanoseconds, and no interruption."
                )
            }
        case .missingFirstSample:
            guard stream.timing.firstSampleNanoseconds == nil,
                  stream.writerOutcome == .absent,
                  stream.fileName == nil else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' marked missing-first-sample must have no timing and an absent writer outcome."
                )
            }
        case .interrupted:
            guard stream.interruption != nil else {
                throw RecordSessionError.validationFailed(
                    "Interrupted stream '\(expectedKind.rawValue)' must include interruption metadata."
                )
            }
            if stream.writerOutcome != .absent {
                guard stream.timing.firstSampleNanoseconds != nil else {
                    throw RecordSessionError.validationFailed(
                        "Interrupted stream '\(expectedKind.rawValue)' with a retained file must record firstSampleNanoseconds."
                    )
                }
            }
        case .partiallyRecovered:
            guard stream.writerOutcome != .absent,
                  stream.fileName != nil,
                  stream.timing.firstSampleNanoseconds != nil else {
                throw RecordSessionError.validationFailed(
                    "Partially recovered stream '\(expectedKind.rawValue)' must retain a file and firstSampleNanoseconds; use 'failed' or 'missing-first-sample' when absent."
                )
            }
        case .failed:
            guard stream.writerOutcome != .finalized else {
                throw RecordSessionError.validationFailed(
                    "Failed stream '\(expectedKind.rawValue)' cannot declare a finalized writer outcome."
                )
            }
            guard stream.interruption != nil || interruption != nil else {
                throw RecordSessionError.validationFailed(
                    "Failed stream '\(expectedKind.rawValue)' requires stream or take interruption metadata."
                )
            }
        }

        // Take status vs stream status consistency.
        switch status {
        case .inProgress:
            guard stream.status != .completed, stream.status != .partiallyRecovered else {
                throw RecordSessionError.validationFailed(
                    "In-progress take cannot contain \(stream.status.rawValue) stream '\(expectedKind.rawValue)'."
                )
            }
        case .completed:
            guard stream.status == .completed,
                  stream.writerOutcome == .finalized,
                  stream.embeddedAudioInterruption == nil else {
                throw RecordSessionError.validationFailed(
                    "Completed take cannot contain non-completed stream '\(expectedKind.rawValue)' (\(stream.status.rawValue)) or embedded audio interruption."
                )
            }
        case .interrupted:
            guard stream.status != .pending, stream.status != .recording, stream.status != .partiallyRecovered else {
                throw RecordSessionError.validationFailed(
                    "Interrupted take cannot contain \(stream.status.rawValue) stream '\(expectedKind.rawValue)'."
                )
            }
        case .partiallyRecovered:
            guard stream.status != .pending, stream.status != .recording else {
                throw RecordSessionError.validationFailed(
                    "Partially recovered take cannot contain active stream '\(expectedKind.rawValue)' (\(stream.status.rawValue))."
                )
            }
        case .failed:
            guard stream.status != .pending,
                  stream.status != .recording,
                  stream.status != .completed,
                  stream.status != .partiallyRecovered,
                  stream.writerOutcome != .finalized else {
                throw RecordSessionError.validationFailed(
                    "Failed take cannot contain \(stream.status.rawValue) or finalized stream '\(expectedKind.rawValue)'."
                )
            }
        }

        // Writer metadata invariants.
        if expectedKind != .screen, stream.sourceDevice?.screenTargetKind != nil {
            throw RecordSessionError.validationFailed("Only the screen stream may specify screenTargetKind.")
        }

        if let video = stream.video {
            guard expectedKind != .microphone else {
                throw RecordSessionError.validationFailed("Microphone stream must not carry video metadata.")
            }
            guard video.width > 0, video.height > 0 else {
                throw RecordSessionError.validationFailed(
                    "Stream '\(expectedKind.rawValue)' video dimensions must be positive."
                )
            }
            if let fps = video.nominalFrameRate {
                guard fps.isFinite, fps > 0 else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' nominalFrameRate must be finite and positive."
                    )
                }
            }
            if let rotation = video.rotationDegrees {
                guard [0, 90, 180, 270].contains(rotation) else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' rotationDegrees must be 0, 90, 180, or 270."
                    )
                }
            }
            for (label, value) in [
                ("colorPrimaries", video.colorPrimaries),
                ("transferFunction", video.transferFunction),
                ("yCbCrMatrix", video.yCbCrMatrix),
            ] {
                if let value {
                    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          !RecordSessionPath.containsControlCharacters(value) else {
                        throw RecordSessionError.validationFailed(
                            "Stream '\(expectedKind.rawValue)' \(label) must be non-empty without control characters."
                        )
                    }
                }
            }
            if let bitDepth = video.bitDepth {
                guard bitDepth > 0 else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' bitDepth must be positive."
                    )
                }
            }
        } else if expectedKind != .microphone, stream.writerOutcome == .finalized {
            throw RecordSessionError.validationFailed(
                "Finalized \(expectedKind.rawValue) stream must include video metadata."
            )
        }

        if let audio = stream.audio {
            switch expectedKind {
            case .microphone, .camera:
                guard audio.content == .microphone else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio content must be 'microphone', got '\(audio.content.rawValue)'."
                    )
                }
            case .screen:
                guard audio.content == .systemAudio else {
                    throw RecordSessionError.validationFailed(
                        "Screen stream audio content must be 'system-audio', got '\(audio.content.rawValue)'."
                    )
                }
            }
            if let sampleRate = audio.sampleRate {
                guard sampleRate.isFinite, sampleRate > 0 else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio sampleRate must be finite and positive."
                    )
                }
            }
            if let channels = audio.channels {
                guard channels > 0 else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio channels must be positive."
                    )
                }
            }
            if let duplicateTarget = audio.duplicateOf {
                guard duplicateTarget != expectedKind else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio cannot mark itself as a duplicate."
                    )
                }
                guard let targetStream = streams[duplicateTarget] else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio marks duplicateOf '\(duplicateTarget.rawValue)', which is not present in the session."
                    )
                }
                guard duplicateTarget == .microphone || targetStream.audio != nil else {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio marks duplicateOf '\(duplicateTarget.rawValue)', which has no audio track."
                    )
                }
                if let targetAudio = targetStream.audio, targetAudio.content != audio.content {
                    throw RecordSessionError.validationFailed(
                        "Stream '\(expectedKind.rawValue)' audio ('\(audio.content.rawValue)') cannot duplicate mismatched audio content '\(targetAudio.content.rawValue)' on '\(duplicateTarget.rawValue)'."
                    )
                }
                if targetStream.audio?.duplicateOf == expectedKind {
                    throw RecordSessionError.validationFailed(
                        "Circular duplicate audio reference between '\(expectedKind.rawValue)' and '\(duplicateTarget.rawValue)'."
                    )
                }
            }
        } else if expectedKind == .microphone, stream.writerOutcome == .finalized {
            throw RecordSessionError.validationFailed("Finalized microphone stream must include audio metadata.")
        }
    }

    private func validateAttachments() throws {
        var copiedFileNames: Set<String> = []
        for attachment in attachments {
            guard attachment.index >= 0 else {
                throw RecordSessionError.validationFailed(
                    "Attachment index must be non-negative, got \(attachment.index)."
                )
            }
            guard !attachment.originalPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !RecordSessionPath.containsControlCharacters(attachment.originalPath) else {
                throw RecordSessionError.validationFailed(
                    "Attachment originalPath must be non-empty without control characters."
                )
            }
            if let copiedFileName = attachment.copiedFileName {
                let prefix = "attachments/"
                guard copiedFileName.hasPrefix(prefix) else {
                    throw RecordSessionError.invalidPath(
                        "Copied attachment path '\(copiedFileName)' must stay inside 'attachments/'."
                    )
                }
                let leaf = String(copiedFileName.dropFirst(prefix.count))
                _ = try RecordSessionPath.validateLocalFileName(leaf)
                let key = copiedFileName.lowercased()
                guard copiedFileNames.insert(key).inserted else {
                    throw RecordSessionError.invalidPath(
                        "Duplicate copied attachment path '\(copiedFileName)' in manifest."
                    )
                }
            }
        }
    }

    private func validateCues() throws {
        var previousClockNS: Int64?
        for cue in cues {
            guard cue.clockNanoseconds >= 0 else {
                throw RecordSessionError.validationFailed(
                    "Cue clockNanoseconds must be non-negative."
                )
            }
            guard cue.clockNanoseconds >= clock.originNanoseconds else {
                throw RecordSessionError.validationFailed(
                    "Cue clockNanoseconds (\(cue.clockNanoseconds)) precedes clock.originNanoseconds (\(clock.originNanoseconds))."
                )
            }
            if let endNanoseconds = clock.endNanoseconds {
                guard cue.clockNanoseconds <= endNanoseconds else {
                    throw RecordSessionError.validationFailed(
                        "Cue clockNanoseconds (\(cue.clockNanoseconds)) exceeds clock.endNanoseconds (\(endNanoseconds))."
                    )
                }
            }
            _ = try RecordClock.offsetNanoseconds(from: clock.originNanoseconds, to: cue.clockNanoseconds)
            if let previous = previousClockNS, cue.clockNanoseconds < previous {
                throw RecordSessionError.validationFailed(
                    "Cues must be sorted in non-decreasing clockNanoseconds order (\(cue.clockNanoseconds) < \(previous))."
                )
            }
            switch cue.kind {
            case .mark, .focusNext, .redoFromHere:
                break
            case let .layout(number):
                guard number >= 1 else {
                    throw RecordSessionError.validationFailed(
                        "Layout cue number must be at least 1, got \(number)."
                    )
                }
            case let .contentStart(index):
                guard index >= 0 else {
                    throw RecordSessionError.validationFailed(
                        "Content start cue index must be non-negative, got \(index)."
                    )
                }
            }
            previousClockNS = cue.clockNanoseconds
        }
    }

    private func validateInterruption(_ interruption: RecordInterruption, context: String) throws {
        if let clockNanoseconds = interruption.clockNanoseconds {
            guard clockNanoseconds >= 0 else {
                throw RecordSessionError.validationFailed(
                    "Interruption clockNanoseconds on \(context) must be non-negative."
                )
            }
            guard let offsetNanoseconds = interruption.offsetNanoseconds else {
                throw RecordSessionError.validationFailed(
                    "Interruption on \(context) with clockNanoseconds must include offsetNanoseconds."
                )
            }
            let expected = try RecordClock.offsetNanoseconds(from: clock.originNanoseconds, to: clockNanoseconds)
            guard expected == offsetNanoseconds else {
                throw RecordSessionError.validationFailed(
                    "Interruption offsetNanoseconds on \(context) does not match clockNanoseconds - clock.originNanoseconds."
                )
            }
        } else if interruption.offsetNanoseconds != nil {
            throw RecordSessionError.validationFailed(
                "Interruption on \(context) without clockNanoseconds must not specify offsetNanoseconds."
            )
        }
    }

    private func reserveLocalFileName(_ fileName: String, in reserved: inout Set<String>) throws {
        let key = fileName.lowercased()
        guard reserved.insert(key).inserted else {
            throw RecordSessionError.invalidPath("Duplicate local media filename '\(fileName)' in manifest.")
        }
    }

    // MARK: - Single-Pass Bounded Coding & Anchored Read/Inspect

    public func encode() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        guard data.count <= Self.maxManifestBytes else {
            throw RecordSessionError.payloadTooLarge(byteCount: data.count, limit: Self.maxManifestBytes)
        }
        return data
    }

    /// Decodes a manifest in a single pass within an enforced byte bound.
    public static func decode(from data: Data, maxBytes: Int = RecordSession.maxManifestBytes) throws -> RecordSession {
        guard maxBytes > 0 else {
            throw RecordSessionError.validationFailed("Manifest byte limit must be positive.")
        }
        guard data.count <= maxBytes else {
            throw RecordSessionError.payloadTooLarge(byteCount: data.count, limit: maxBytes)
        }
        guard !data.isEmpty else {
            throw RecordSessionError.malformedManifest("Manifest data is empty.")
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(RecordSession.self, from: data)
        } catch let error as RecordSessionError {
            throw error
        } catch let error as DecodingError {
            throw RecordSessionError.malformedManifest(describeDecodingError(error))
        } catch {
            throw RecordSessionError.malformedManifest(error.localizedDescription)
        }
    }

    /// Loads and validates `session.json` anchored to `takeDirectory`.
    /// Refuses symlinks (live or dangling), non-directories, non-regular files, and oversized manifests.
    public static func load(fromTakeDirectory takeDirectory: URL,
                            maxBytes: Int = RecordSession.maxManifestBytes) throws -> RecordSession {
        let directoryPath = try RecordTakeStorage.normalizedDirectoryPath(takeDirectory)
        let dirFD = try RecordTakeStorage.openAnchoredDirectory(atPath: directoryPath)
        defer { _ = Darwin.close(dirFD) }
        let (data, _) = try RecordTakeStorage.readAnchoredRegularFile(
            named: manifestFileName,
            in: dirFD,
            directoryPath: directoryPath,
            maxBytes: maxBytes
        )
        return try decode(from: data, maxBytes: maxBytes)
    }

    /// Loads `session.json` and independently observes each stream's declared file anchored to `takeDirectory`.
    /// Codec-level playability remains `.unverified` unless an independent `codecVerifier` evaluates an
    /// observed non-empty regular readable file.
    public static func inspect(
        takeDirectory: URL,
        maxManifestBytes: Int = RecordSession.maxManifestBytes,
        codecVerifier: ((RecordStream, RecordObservedRegularFile) throws -> RecordCodecPlayability)? = nil
    ) throws -> RecordTakeInspection {
        let directoryPath = try RecordTakeStorage.normalizedDirectoryPath(takeDirectory)
        let dirFD = try RecordTakeStorage.openAnchoredDirectory(atPath: directoryPath)
        defer { _ = Darwin.close(dirFD) }
        return try RecordTakeStorage.inspectAnchoredDirectory(
            dirFD: dirFD,
            directoryPath: directoryPath,
            maxManifestBytes: maxManifestBytes,
            codecVerifier: codecVerifier
        )
    }

    // MARK: - Canonical UTC Date Encoding (Independent of Caller Strategies)

    private static let minValidDateSeconds: Double = -62_135_596_800 // 0001-01-01T00:00:00Z
    private static let maxValidDateSeconds: Double = 253_402_300_799 // 9999-12-31T23:59:59Z

    private static func normalizeCreatedAt(_ date: Date) throws -> Date {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else {
            throw RecordSessionError.validationFailed("Session createdAt must be finite.")
        }
        let wholeSeconds = floor(seconds)
        guard wholeSeconds >= minValidDateSeconds, wholeSeconds <= maxValidDateSeconds else {
            throw RecordSessionError.validationFailed("Session createdAt is outside the 0001...9999 UTC range.")
        }
        return Date(timeIntervalSince1970: wholeSeconds)
    }

    private static func formatCanonicalUTCDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func parseCanonicalUTCDate(_ string: String) throws -> Date {
        guard string.count == 20, string.hasSuffix("Z"), string.allSatisfy(\.isASCII) else {
            throw RecordSessionError.malformedManifest(
                "Expected canonical UTC ISO-8601 date (YYYY-MM-DDTHH:MM:SSZ), got '\(string)'."
            )
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        guard let parsed = formatter.date(from: string) else {
            throw RecordSessionError.malformedManifest(
                "Expected canonical UTC ISO-8601 date (YYYY-MM-DDTHH:MM:SSZ), got '\(string)'."
            )
        }
        let normalized = try normalizeCreatedAt(parsed)
        guard formatCanonicalUTCDate(normalized) == string else {
            throw RecordSessionError.malformedManifest(
                "Expected canonical UTC ISO-8601 date (YYYY-MM-DDTHH:MM:SSZ), got '\(string)'."
            )
        }
        return normalized
    }

    private static func describeDecodingError(_ error: DecodingError) -> String {
        switch error {
        case let .dataCorrupted(context):
            return formatCodingContext(context)
        case let .keyNotFound(key, context):
            let path = formatCodingPath(context.codingPath + [key])
            return "Missing required key '\(path)'."
        case let .typeMismatch(_, context):
            return "Type mismatch at '\(formatCodingPath(context.codingPath))': \(context.debugDescription)"
        case let .valueNotFound(_, context):
            return "Missing value at '\(formatCodingPath(context.codingPath))': \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func formatCodingContext(_ context: DecodingError.Context) -> String {
        let path = formatCodingPath(context.codingPath)
        if path.isEmpty {
            return context.debugDescription
        }
        return "\(path): \(context.debugDescription)"
    }

    private static func formatCodingPath(_ codingPath: [CodingKey]) -> String {
        codingPath.map { key in
            if let index = key.intValue {
                return "[\(index)]"
            }
            return key.stringValue
        }.joined(separator: ".")
    }
}

/// Single serialized owner for a take directory.
///
/// Acquires an exclusive non-blocking `flock` on the anchored take directory descriptor and serializes
/// all manifest publication, checkpoint replacement, and local media target operations under one owner.
public final class RecordTakeOwner: @unchecked Sendable {
    private struct TrackedManifest {
        let sessionID: UUID
        let takeNumber: Int
        let fileIdentity: RecordTakeStorage.FileIdentity
    }

    public let directoryURL: URL
    public let takeNumber: Int?

    private let directoryPath: String
    private let lock = NSLock()
    private var directoryFD: Int32
    private var trackedManifest: TrackedManifest?

    private init(directoryURL: URL, directoryPath: String, takeNumber: Int?, directoryFD: Int32) {
        self.directoryURL = directoryURL
        self.directoryPath = directoryPath
        self.takeNumber = takeNumber
        self.directoryFD = directoryFD
    }

    deinit {
        close()
    }

    /// Atomically claims the next monotonic `Take N` directory under `sessionDirectory` using exclusive
    /// `mkdirat`, retrying only on collision (`EEXIST`) and immediately failing on any other error.
    public static func claimNextTake(in sessionDirectory: URL,
                                     createSessionDirectory: Bool = true) throws -> RecordTakeOwner {
        try claimNextTake(in: sessionDirectory, createSessionDirectory: createSessionDirectory) { dirFD, name, mode in
            name.withCString { cName in
                Darwin.mkdirat(dirFD, cName, mode) == 0 ? 0 : errno
            }
        }
    }

    internal static func claimNextTake(
        in sessionDirectory: URL,
        createSessionDirectory: Bool = true,
        makeDirectory: (Int32, String, mode_t) -> Int32
    ) throws -> RecordTakeOwner {
        let sessionPath = try RecordTakeStorage.normalizedDirectoryPath(sessionDirectory)
        let sessionFD = try RecordTakeStorage.openOrCreateSessionDirectory(
            atPath: sessionPath,
            createIfMissing: createSessionDirectory
        )
        defer { _ = Darwin.close(sessionFD) }

        var nextCandidate = 1
        while true {
            let existingNames = try RecordTakeStorage.listDirectoryEntries(in: sessionFD, path: sessionPath)
            let highest = existingNames.compactMap(RecordTakeNaming.takeNumber(from:)).max() ?? 0
            guard highest < Int.max else {
                throw RecordSessionError.validationFailed("Take number overflow in '\(sessionPath)'.")
            }
            let candidate = max(nextCandidate, highest + 1)
            let folderName = try RecordTakeNaming.takeFolderName(for: candidate)
            let takePath = RecordTakeStorage.join(sessionPath, folderName)

            let mkdirCode = makeDirectory(sessionFD, folderName, mode_t(0o755))
            if mkdirCode == 0 {
                try RecordTakeStorage.syncDirectoryIfSupported(sessionFD, path: sessionPath)
                let takeFD = try RecordTakeStorage.openAnchoredChildDirectory(
                    named: folderName,
                    in: sessionFD,
                    path: takePath
                )
                do {
                    try RecordTakeStorage.acquireExclusiveOwnerLock(on: takeFD, path: takePath)
                } catch {
                    _ = Darwin.close(takeFD)
                    throw error
                }
                let takeURL = URL(fileURLWithPath: takePath, isDirectory: true)
                return RecordTakeOwner(
                    directoryURL: takeURL,
                    directoryPath: takePath,
                    takeNumber: candidate,
                    directoryFD: takeFD
                )
            }

            if mkdirCode == EEXIST {
                guard candidate < Int.max else {
                    throw RecordSessionError.validationFailed("Take number overflow in '\(sessionPath)'.")
                }
                nextCandidate = candidate + 1
                continue
            }
            throw RecordSessionError.ioFailed(operation: "claim take directory", path: takePath, code: mkdirCode)
        }
    }

    /// Opens an existing take directory and acquires the exclusive owner contract.
    /// Refuses symlinks (live or dangling), non-directories, and already-owned takes.
    public static func openExisting(at takeDirectory: URL) throws -> RecordTakeOwner {
        let takePath = try RecordTakeStorage.normalizedDirectoryPath(takeDirectory)
        let takeFD = try RecordTakeStorage.openAnchoredDirectory(atPath: takePath)
        do {
            try RecordTakeStorage.acquireExclusiveOwnerLock(on: takeFD, path: takePath)
        } catch {
            _ = Darwin.close(takeFD)
            throw error
        }
        let takeURL = URL(fileURLWithPath: takePath, isDirectory: true)
        let inferredNumber = RecordTakeNaming.takeNumber(from: takeURL.lastPathComponent)
        return RecordTakeOwner(
            directoryURL: takeURL,
            directoryPath: takePath,
            takeNumber: inferredNumber,
            directoryFD: takeFD
        )
    }

    /// Publishes the initial `session.json` non-destructively into the take directory.
    /// Fails without modifying disk if any entry (regular file, symlink, dangling symlink, directory,
    /// or FIFO) already exists at `session.json`.
    public func publishInitial(_ session: RecordSession) throws {
        try publishInitial(
            session,
            renameExclusive: RecordTakeStorage.defaultRenameExclusive,
            linkEntry: RecordTakeStorage.defaultLinkEntry
        )
    }

    internal func publishInitial(
        _ session: RecordSession,
        renameExclusive: (Int32, String, String) -> Int32,
        linkEntry: (Int32, String, String) -> Int32
    ) throws {
        try withOpenDirectory { dirFD in
            try validateOwnershipTakeNumber(for: session)
            let data = try session.encode()
            let manifestPath = RecordTakeStorage.join(directoryPath, RecordSession.manifestFileName)

            if let existing = try RecordTakeStorage.inspectEntryNoFollow(
                named: RecordSession.manifestFileName,
                in: dirFD,
                path: manifestPath
            ) {
                let kind = RecordTakeStorage.describeFileType(existing.st_mode)
                throw RecordSessionError.invalidTarget(
                    "Refusing initial publication because '\(manifestPath)' already exists (\(kind))."
                )
            }

            let staged = try RecordTakeStorage.stageTemporaryManifest(
                data: data,
                in: dirFD,
                directoryPath: directoryPath
            )
            var published = false
            defer {
                if !published {
                    _ = RecordTakeStorage.unlinkEntry(named: staged.tempName, in: dirFD)
                }
            }

            try RecordTakeStorage.publishExclusively(
                tempName: staged.tempName,
                to: RecordSession.manifestFileName,
                data: data,
                in: dirFD,
                directoryPath: directoryPath,
                targetPath: manifestPath,
                renameExclusive: renameExclusive,
                linkEntry: linkEntry
            )
            published = true
            try RecordTakeStorage.syncDirectoryIfSupported(dirFD, path: directoryPath)
            guard let postPublishStat = try RecordTakeStorage.inspectEntryNoFollow(
                named: RecordSession.manifestFileName,
                in: dirFD,
                path: manifestPath
            ), (postPublishStat.st_mode & S_IFMT) == S_IFREG else {
                throw RecordSessionError.invalidTarget(
                    "Published manifest at '\(manifestPath)' could not be verified after initial publication."
                )
            }
            trackedManifest = TrackedManifest(
                sessionID: session.id,
                takeNumber: session.takeNumber,
                fileIdentity: RecordTakeStorage.FileIdentity(postPublishStat)
            )
        }
    }

    /// Intentionally replaces an existing valid `session.json` checkpoint for the same take (`id` and
    /// `takeNumber`) by same-directory atomic replacement.
    /// Refuses missing targets, symlinks (live or dangling), non-regular files, corrupt/unrelated files,
    /// and manifests belonging to a different take or replaced unexpectedly outside this owner.
    public func replaceCheckpoint(_ session: RecordSession) throws {
        try withOpenDirectory { dirFD in
            try validateOwnershipTakeNumber(for: session)
            let data = try session.encode()
            let manifestPath = RecordTakeStorage.join(directoryPath, RecordSession.manifestFileName)

            guard let existingStat = try RecordTakeStorage.inspectEntryNoFollow(
                named: RecordSession.manifestFileName,
                in: dirFD,
                path: manifestPath
            ) else {
                throw RecordSessionError.invalidTarget(
                    "Cannot replace checkpoint at '\(manifestPath)' because no existing manifest is present."
                )
            }
            guard (existingStat.st_mode & S_IFMT) == S_IFREG else {
                let kind = RecordTakeStorage.describeFileType(existingStat.st_mode)
                throw RecordSessionError.invalidTarget(
                    "Refusing to replace non-regular target '\(manifestPath)' (\(kind))."
                )
            }

            let existingData: Data
            let existingIdentity: RecordTakeStorage.FileIdentity
            do {
                (existingData, existingIdentity) = try RecordTakeStorage.readAnchoredRegularFile(
                    named: RecordSession.manifestFileName,
                    in: dirFD,
                    directoryPath: directoryPath,
                    maxBytes: RecordSession.maxManifestBytes
                )
            } catch let error as RecordSessionError {
                throw RecordSessionError.invalidTarget(
                    "Refusing to replace unreadable or invalid target '\(manifestPath)': \(error.localizedDescription)"
                )
            }

            let existingSession: RecordSession
            do {
                existingSession = try RecordSession.decode(from: existingData)
            } catch let error as RecordSessionError {
                throw RecordSessionError.invalidTarget(
                    "Refusing to overwrite non-manifest or invalid target '\(manifestPath)': \(error.localizedDescription)"
                )
            }

            guard existingSession.id == session.id, existingSession.takeNumber == session.takeNumber else {
                throw RecordSessionError.invalidTarget(
                    "Refusing to overwrite manifest for session \(existingSession.id.uuidString) take \(existingSession.takeNumber) with session \(session.id.uuidString) take \(session.takeNumber)."
                )
            }
            if let tracked = trackedManifest {
                guard tracked.sessionID == session.id,
                      tracked.takeNumber == session.takeNumber,
                      tracked.fileIdentity == existingIdentity else {
                    throw RecordSessionError.invalidTarget(
                        "Existing manifest at '\(manifestPath)' changed unexpectedly outside this take owner."
                    )
                }
            }

            let staged = try RecordTakeStorage.stageTemporaryManifest(
                data: data,
                in: dirFD,
                directoryPath: directoryPath
            )
            var published = false
            defer {
                if !published {
                    _ = RecordTakeStorage.unlinkEntry(named: staged.tempName, in: dirFD)
                }
            }

            // Re-verify the destination is still the exact validated regular file immediately before renameat.
            guard let currentStat = try RecordTakeStorage.inspectEntryNoFollow(
                named: RecordSession.manifestFileName,
                in: dirFD,
                path: manifestPath
            ),
                  (currentStat.st_mode & S_IFMT) == S_IFREG,
                  RecordTakeStorage.FileIdentity(currentStat) == existingIdentity else {
                throw RecordSessionError.invalidTarget(
                    "Manifest target '\(manifestPath)' changed before atomic replacement."
                )
            }

            let renameResult = staged.tempName.withCString { cSource in
                RecordSession.manifestFileName.withCString { cTarget in
                    Darwin.renameat(dirFD, cSource, dirFD, cTarget)
                }
            }
            guard renameResult == 0 else {
                throw RecordSessionError.ioFailed(
                    operation: "atomically replace manifest",
                    path: manifestPath,
                    code: errno
                )
            }
            published = true
            try RecordTakeStorage.syncDirectoryIfSupported(dirFD, path: directoryPath)
            guard let postRenameStat = try RecordTakeStorage.inspectEntryNoFollow(
                named: RecordSession.manifestFileName,
                in: dirFD,
                path: manifestPath
            ), (postRenameStat.st_mode & S_IFMT) == S_IFREG else {
                throw RecordSessionError.invalidTarget(
                    "Published manifest at '\(manifestPath)' could not be verified after checkpoint replacement."
                )
            }
            trackedManifest = TrackedManifest(
                sessionID: session.id,
                takeNumber: session.takeNumber,
                fileIdentity: RecordTakeStorage.FileIdentity(postRenameStat)
            )
        }
    }

    /// Loads `session.json` anchored to this owner's take directory descriptor.
    public func loadManifest(maxBytes: Int = RecordSession.maxManifestBytes) throws -> RecordSession {
        try withOpenDirectory { dirFD in
            let (data, _) = try RecordTakeStorage.readAnchoredRegularFile(
                named: RecordSession.manifestFileName,
                in: dirFD,
                directoryPath: directoryPath,
                maxBytes: maxBytes
            )
            return try RecordSession.decode(from: data, maxBytes: maxBytes)
        }
    }

    /// Validates a safe local media filename and verifies no entry (regular file, symlink, dangling symlink,
    /// directory, or FIFO) already occupies that slot inside the owned take directory.
    public func prepareMediaFileURL(named fileName: String) throws -> URL {
        try withOpenDirectory { dirFD in
            let validated = try RecordSessionPath.validateLocalFileName(fileName)
            let mediaPath = RecordTakeStorage.join(directoryPath, validated)
            if let existing = try RecordTakeStorage.inspectEntryNoFollow(
                named: validated,
                in: dirFD,
                path: mediaPath
            ) {
                let kind = RecordTakeStorage.describeFileType(existing.st_mode)
                throw RecordSessionError.invalidTarget(
                    "Media slot '\(mediaPath)' is already occupied (\(kind))."
                )
            }
            return URL(fileURLWithPath: mediaPath, isDirectory: false)
        }
    }

    /// Independently observes a local media filename anchored to this owner's take directory descriptor.
    public func observeStreamFile(_ fileName: String) throws -> RecordFileObservation {
        try withOpenDirectory { dirFD in
            RecordTakeStorage.observeStreamFile(named: fileName, in: dirFD)
        }
    }

    /// Inspects `session.json` and independently observes each stream's declared file anchored to this owner.
    public func inspect(
        maxManifestBytes: Int = RecordSession.maxManifestBytes,
        codecVerifier: ((RecordStream, RecordObservedRegularFile) throws -> RecordCodecPlayability)? = nil
    ) throws -> RecordTakeInspection {
        try withOpenDirectory { dirFD in
            try RecordTakeStorage.inspectAnchoredDirectory(
                dirFD: dirFD,
                directoryPath: directoryPath,
                maxManifestBytes: maxManifestBytes,
                codecVerifier: codecVerifier
            )
        }
    }

    /// Releases the exclusive take directory lock and closes the anchored directory descriptor.
    /// Safe to call more than once.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard directoryFD >= 0 else { return }
        _ = Darwin.close(directoryFD)
        directoryFD = -1
        trackedManifest = nil
    }

    private func withOpenDirectory<T>(_ body: (Int32) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard directoryFD >= 0 else {
            throw RecordSessionError.ownerClosed(path: directoryPath)
        }
        return try body(directoryFD)
    }

    private func validateOwnershipTakeNumber(for session: RecordSession) throws {
        if let takeNumber, session.takeNumber != takeNumber {
            throw RecordSessionError.validationFailed(
                "Manifest takeNumber \(session.takeNumber) does not match owned take directory Take \(takeNumber)."
            )
        }
    }
}

// MARK: - Anchored POSIX Take Storage Helpers

internal enum RecordTakeStorage {
    struct FileIdentity: Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let birthSeconds: Int
        let birthNanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }
    }

    struct StagedFile {
        let tempName: String
        let identity: FileIdentity
    }

    static func normalizedDirectoryPath(_ url: URL) throws -> String {
        guard url.isFileURL else {
            throw RecordSessionError.invalidPath("Directory location must be a file URL.")
        }
        var path = url.standardizedFileURL.path
        guard !path.isEmpty, !path.contains("\0") else {
            throw RecordSessionError.invalidPath("Directory path must be non-empty without NUL bytes.")
        }
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func join(_ directoryPath: String, _ name: String) -> String {
        directoryPath == "/" ? "/\(name)" : "\(directoryPath)/\(name)"
    }

    static func openAnchoredDirectory(atPath path: String) throws -> Int32 {
        let fd = path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        if fd >= 0 {
            return fd
        }
        let code = errno
        if code == ELOOP {
            throw RecordSessionError.invalidPath("Refusing to follow symlink directory at '\(path)'.")
        }
        if code == ENOTDIR {
            throw RecordSessionError.invalidPath("Expected a directory at '\(path)'.")
        }
        throw RecordSessionError.ioFailed(operation: "open directory", path: path, code: code)
    }

    static func openAnchoredChildDirectory(named name: String, in parentFD: Int32, path: String) throws -> Int32 {
        let fd = name.withCString { cName in
            Darwin.openat(parentFD, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        if fd >= 0 {
            return fd
        }
        let code = errno
        if code == ELOOP {
            throw RecordSessionError.invalidPath("Refusing to follow symlink directory at '\(path)'.")
        }
        if code == ENOTDIR {
            throw RecordSessionError.invalidPath("Expected a directory at '\(path)'.")
        }
        throw RecordSessionError.ioFailed(operation: "open directory", path: path, code: code)
    }

    static func openOrCreateSessionDirectory(atPath path: String, createIfMissing: Bool) throws -> Int32 {
        let initialFD = path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        if initialFD >= 0 {
            return initialFD
        }
        let openCode = errno
        if openCode == ELOOP {
            throw RecordSessionError.invalidPath("Refusing to follow symlink session directory at '\(path)'.")
        }
        if openCode == ENOTDIR {
            throw RecordSessionError.invalidPath("Session location '\(path)' is not a directory.")
        }
        guard openCode == ENOENT, createIfMissing else {
            throw RecordSessionError.ioFailed(operation: "open session directory", path: path, code: openCode)
        }

        let created = path.withCString { cPath in
            Darwin.mkdir(cPath, mode_t(0o755))
        }
        if created != 0 {
            let mkdirCode = errno
            if mkdirCode == ENOENT {
                let parentURL = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
                let retry = path.withCString { cPath in
                    Darwin.mkdir(cPath, mode_t(0o755))
                }
                if retry != 0 {
                    let retryCode = errno
                    if retryCode != EEXIST {
                        throw RecordSessionError.ioFailed(
                            operation: "create session directory",
                            path: path,
                            code: retryCode
                        )
                    }
                }
            } else if mkdirCode != EEXIST {
                throw RecordSessionError.ioFailed(
                    operation: "create session directory",
                    path: path,
                    code: mkdirCode
                )
            }
        }
        return try openAnchoredDirectory(atPath: path)
    }

    static func acquireExclusiveOwnerLock(on dirFD: Int32, path: String) throws {
        while flock(dirFD, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == EWOULDBLOCK {
                throw RecordSessionError.takeAlreadyOwned(path: path)
            }
            throw RecordSessionError.ioFailed(operation: "lock take directory", path: path, code: code)
        }
    }

    static func listDirectoryEntries(in dirFD: Int32, path: String) throws -> [String] {
        let duplicate = Darwin.dup(dirFD)
        guard duplicate >= 0 else {
            throw RecordSessionError.ioFailed(operation: "duplicate directory descriptor", path: path, code: errno)
        }
        guard let stream = Darwin.fdopendir(duplicate) else {
            let code = errno
            _ = Darwin.close(duplicate)
            throw RecordSessionError.ioFailed(operation: "read directory", path: path, code: code)
        }
        defer { _ = Darwin.closedir(stream) }
        Darwin.rewinddir(stream)

        var names: [String] = []
        while true {
            errno = 0
            guard let entry = Darwin.readdir(stream) else {
                let code = errno
                if code == 0 {
                    return names
                }
                throw RecordSessionError.ioFailed(operation: "read directory", path: path, code: code)
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name != ".", name != ".." {
                names.append(name)
            }
        }
    }

    static func inspectEntryNoFollow(named name: String, in dirFD: Int32, path: String) throws -> stat? {
        var info = stat()
        let result = name.withCString { cName in
            Darwin.fstatat(dirFD, cName, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result == 0 {
            return info
        }
        let code = errno
        if code == ENOENT {
            return nil
        }
        throw RecordSessionError.ioFailed(operation: "inspect entry", path: path, code: code)
    }

    static func readAnchoredRegularFile(named name: String, in dirFD: Int32,
                                        directoryPath: String, maxBytes: Int) throws -> (Data, FileIdentity) {
        guard maxBytes > 0 else {
            throw RecordSessionError.validationFailed("Manifest byte limit must be positive.")
        }
        let fullPath = join(directoryPath, name)
        let fd = name.withCString { cName in
            Darwin.openat(dirFD, cName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        if fd < 0 {
            let code = errno
            if code == ELOOP {
                throw RecordSessionError.invalidPath("Refusing to follow symlink at '\(fullPath)'.")
            }
            throw RecordSessionError.ioFailed(operation: "open file", path: fullPath, code: code)
        }
        defer { _ = Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else {
            throw RecordSessionError.ioFailed(operation: "stat file", path: fullPath, code: errno)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            let kind = describeFileType(info.st_mode)
            throw RecordSessionError.invalidPath("Expected a regular file at '\(fullPath)', found \(kind).")
        }
        if info.st_size > Int64(maxBytes) {
            let reportedSize = info.st_size > Int64(Int.max) ? Int.max : Int(info.st_size)
            throw RecordSessionError.payloadTooLarge(byteCount: reportedSize, limit: maxBytes)
        }

        var data = Data()
        let chunkLength = min(BoundedInput.chunkSize, maxBytes + 1)
        var buffer = [UInt8](repeating: 0, count: chunkLength)
        while data.count <= maxBytes {
            let requested = min(maxBytes + 1 - data.count, buffer.count)
            let count = Darwin.read(fd, &buffer, requested)
            if count == 0 {
                return (data, FileIdentity(info))
            }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw RecordSessionError.ioFailed(operation: "read file", path: fullPath, code: code)
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw RecordSessionError.payloadTooLarge(byteCount: data.count, limit: maxBytes)
    }

    static func stageTemporaryManifest(data: Data, in dirFD: Int32, directoryPath: String) throws -> StagedFile {
        let tempName = ".\(RecordSession.manifestFileName).tmp-\(UUID().uuidString)"
        let tempPath = join(directoryPath, tempName)
        let fd = tempName.withCString { cName in
            Darwin.openat(dirFD, cName, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, mode_t(0o644))
        }
        guard fd >= 0 else {
            throw RecordSessionError.ioFailed(operation: "create temporary manifest", path: tempPath, code: errno)
        }

        var closed = false
        var succeeded = false
        defer {
            if !closed {
                _ = Darwin.close(fd)
            }
            if !succeeded {
                _ = unlinkEntry(named: tempName, in: dirFD)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw RecordSessionError.ioFailed(
                        operation: "write temporary manifest",
                        path: tempPath,
                        code: code
                    )
                }
                if count == 0 {
                    throw RecordSessionError.ioFailed(
                        operation: "write temporary manifest",
                        path: tempPath,
                        code: EIO
                    )
                }
                written += count
            }
        }

        while Darwin.fsync(fd) != 0 {
            let code = errno
            if code == EINTR { continue }
            throw RecordSessionError.ioFailed(operation: "fsync temporary manifest", path: tempPath, code: code)
        }

        var stagedStat = stat()
        guard Darwin.fstat(fd, &stagedStat) == 0 else {
            throw RecordSessionError.ioFailed(operation: "stat temporary manifest", path: tempPath, code: errno)
        }

        closed = true
        if Darwin.close(fd) != 0 {
            throw RecordSessionError.ioFailed(operation: "close temporary manifest", path: tempPath, code: errno)
        }

        succeeded = true
        return StagedFile(tempName: tempName, identity: FileIdentity(stagedStat))
    }

    static func defaultRenameExclusive(_ dirFD: Int32, _ sourceName: String, _ targetName: String) -> Int32 {
        sourceName.withCString { cSource in
            targetName.withCString { cTarget in
                Darwin.renameatx_np(dirFD, cSource, dirFD, cTarget, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
    }

    static func defaultLinkEntry(_ dirFD: Int32, _ sourceName: String, _ targetName: String) -> Int32 {
        sourceName.withCString { cSource in
            targetName.withCString { cTarget in
                Darwin.linkat(dirFD, cSource, dirFD, cTarget, 0) == 0 ? 0 : errno
            }
        }
    }

    static func writeAllBytes(_ data: Data, to fd: Int32, operation: String, path: String) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw RecordSessionError.ioFailed(
                        operation: operation,
                        path: path,
                        code: code
                    )
                }
                if count == 0 {
                    throw RecordSessionError.ioFailed(
                        operation: operation,
                        path: path,
                        code: EIO
                    )
                }
                written += count
            }
        }
    }

    static func publishExclusively(
        tempName: String,
        to targetName: String,
        data: Data,
        in dirFD: Int32,
        directoryPath: String,
        targetPath: String,
        renameExclusive: (Int32, String, String) -> Int32 = defaultRenameExclusive,
        linkEntry: (Int32, String, String) -> Int32 = defaultLinkEntry
    ) throws {
        let renameCode = renameExclusive(dirFD, tempName, targetName)
        if renameCode == 0 {
            return
        }
        if renameCode == EEXIST {
            throw RecordSessionError.invalidTarget(
                "Refusing initial publication because '\(targetPath)' already exists."
            )
        }
        if renameCode == ENOTSUP || renameCode == ENOSYS || renameCode == EINVAL {
            // Fallback for volumes without RENAME_EXCL: linkat is atomic and never overwrites an existing entry.
            let linkCode = linkEntry(dirFD, tempName, targetName)
            if linkCode == 0 {
                _ = unlinkEntry(named: tempName, in: dirFD)
                return
            }
            if linkCode == EEXIST {
                throw RecordSessionError.invalidTarget(
                    "Refusing initial publication because '\(targetPath)' already exists."
                )
            }
            if linkCode == ENOTSUP || linkCode == EPERM || linkCode == ENOSYS || linkCode == EINVAL {
                // ExFAT/FAT32 fallback: neither RENAME_EXCL nor hard links are supported.
                // Create targetName directly with O_CREAT | O_EXCL | O_NOFOLLOW for atomic exclusivity.
                let fd = targetName.withCString { cTarget in
                    Darwin.openat(
                        dirFD,
                        cTarget,
                        O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,
                        mode_t(0o644)
                    )
                }
                if fd < 0 {
                    let code = errno
                    if code == EEXIST {
                        throw RecordSessionError.invalidTarget(
                            "Refusing initial publication because '\(targetPath)' already exists."
                        )
                    }
                    throw RecordSessionError.ioFailed(operation: "publish manifest", path: targetPath, code: code)
                }
                var closed = false
                var succeeded = false
                defer {
                    if !closed {
                        _ = Darwin.close(fd)
                    }
                    if !succeeded {
                        _ = unlinkEntry(named: targetName, in: dirFD)
                    }
                }
                try writeAllBytes(data, to: fd, operation: "publish manifest", path: targetPath)
                while Darwin.fsync(fd) != 0 {
                    let code = errno
                    if code == EINTR { continue }
                    throw RecordSessionError.ioFailed(operation: "fsync manifest", path: targetPath, code: code)
                }
                closed = true
                if Darwin.close(fd) != 0 {
                    throw RecordSessionError.ioFailed(operation: "close manifest", path: targetPath, code: errno)
                }
                succeeded = true
                _ = unlinkEntry(named: tempName, in: dirFD)
                try syncDirectoryIfSupported(dirFD, path: directoryPath)
                return
            }
            throw RecordSessionError.ioFailed(operation: "publish manifest", path: targetPath, code: linkCode)
        }
        throw RecordSessionError.ioFailed(operation: "publish manifest", path: targetPath, code: renameCode)
    }

    @discardableResult
    static func unlinkEntry(named name: String, in dirFD: Int32) -> Int32 {
        name.withCString { cName in
            Darwin.unlinkat(dirFD, cName, 0)
        }
    }

    static func syncDirectoryIfSupported(_ dirFD: Int32, path: String) throws {
        while Darwin.fsync(dirFD) != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == EINVAL || code == ENOTSUP || code == EOPNOTSUPP || code == ENOSYS {
                return
            }
            throw RecordSessionError.ioFailed(operation: "sync directory", path: path, code: code)
        }
    }

    static func observeStreamFile(named fileName: String, in dirFD: Int32) -> RecordFileObservation {
        do {
            _ = try RecordSessionPath.validateLocalFileName(fileName)
        } catch {
            return .rejectedTarget(.invalidFileName)
        }

        var entryInfo = stat()
        let statResult = fileName.withCString { cName in
            Darwin.fstatat(dirFD, cName, &entryInfo, AT_SYMLINK_NOFOLLOW)
        }
        if statResult != 0 {
            let code = errno
            if code == ENOENT {
                return .missing
            }
            return .unreadable(errno: code)
        }
        let modeType = entryInfo.st_mode & S_IFMT
        if modeType == S_IFLNK {
            return .rejectedTarget(.symlink)
        }
        if modeType != S_IFREG {
            return .rejectedTarget(.nonRegularFile)
        }

        let fd = fileName.withCString { cName in
            Darwin.openat(dirFD, cName, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        }
        if fd < 0 {
            let code = errno
            if code == ELOOP {
                return .rejectedTarget(.symlink)
            }
            if code == ENOENT {
                return .missing
            }
            return .unreadable(errno: code)
        }
        defer { _ = Darwin.close(fd) }

        var fdInfo = stat()
        guard Darwin.fstat(fd, &fdInfo) == 0 else {
            return .unreadable(errno: errno)
        }
        guard (fdInfo.st_mode & S_IFMT) == S_IFREG else {
            return .rejectedTarget(.nonRegularFile)
        }
        return .regularReadable(RecordObservedRegularFile(fileName: fileName, byteCount: fdInfo.st_size))
    }

    static func inspectAnchoredDirectory(
        dirFD: Int32,
        directoryPath: String,
        maxManifestBytes: Int,
        codecVerifier: ((RecordStream, RecordObservedRegularFile) throws -> RecordCodecPlayability)?
    ) throws -> RecordTakeInspection {
        let (data, _) = try readAnchoredRegularFile(
            named: RecordSession.manifestFileName,
            in: dirFD,
            directoryPath: directoryPath,
            maxBytes: maxManifestBytes
        )
        let session = try RecordSession.decode(from: data, maxBytes: maxManifestBytes)

        let inspections = try session.streams.all.map { stream -> RecordStreamInspection in
            let observation: RecordFileObservation
            if let fileName = stream.fileName {
                observation = observeStreamFile(named: fileName, in: dirFD)
            } else {
                observation = .noDeclaredFile
            }

            let playability: RecordCodecPlayability
            if let codecVerifier, case let .regularReadable(observed) = observation {
                if observed.byteCount > 0 {
                    playability = try codecVerifier(stream, observed)
                } else {
                    playability = .unplayable("Observed media file '\(observed.fileName)' is empty.")
                }
            } else {
                playability = .unverified
            }

            return RecordStreamInspection(
                stream: stream,
                fileObservation: observation,
                codecPlayability: playability
            )
        }

        return RecordTakeInspection(session: session, streams: inspections)
    }

    static func describeFileType(_ mode: mode_t) -> String {
        switch mode & S_IFMT {
        case S_IFREG: "regular file"
        case S_IFDIR: "directory"
        case S_IFLNK: "symbolic link"
        case S_IFIFO: "FIFO"
        case S_IFSOCK: "socket"
        case S_IFCHR: "character device"
        case S_IFBLK: "block device"
        default: "non-regular file"
        }
    }
}
