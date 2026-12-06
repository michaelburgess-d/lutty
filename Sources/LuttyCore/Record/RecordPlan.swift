import CoreGraphics
import CoreMedia
import Darwin
import Foundation

/// Serializable screen target choice for Capture planning (maps directly onto `RecordScreenCaptureTarget`).
public enum RecordScreenChoice: Codable, Hashable, Sendable {
    case display(id: UInt32)
    case window(id: UInt32)
    case application(bundleIdentifier: String, displayID: UInt32? = nil)

    /// Equivalent ScreenCaptureKit capture target (always excludes Lutty's own windows for display capture).
    public var captureTarget: RecordScreenCaptureTarget {
        switch self {
        case let .display(id):
            return .display(displayID: CGDirectDisplayID(id), excludeCurrentProcess: true)
        case let .window(id):
            return .window(windowID: CGWindowID(id))
        case let .application(bundleIdentifier, displayID):
            return .application(
                bundleIdentifier: bundleIdentifier,
                displayID: displayID.map { CGDirectDisplayID($0) }
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
        case bundleIdentifier
        case displayID
    }

    private enum Kind: String, Codable {
        case display
        case window
        case application
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .display:
            self = .display(id: try container.decode(UInt32.self, forKey: .id))
        case .window:
            self = .window(id: try container.decode(UInt32.self, forKey: .id))
        case .application:
            self = .application(
                bundleIdentifier: try container.decode(String.self, forKey: .bundleIdentifier),
                displayID: try container.decodeIfPresent(UInt32.self, forKey: .displayID)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .display(id):
            try container.encode(Kind.display, forKey: .kind)
            try container.encode(id, forKey: .id)
        case let .window(id):
            try container.encode(Kind.window, forKey: .kind)
            try container.encode(id, forKey: .id)
        case let .application(bundleIdentifier, displayID):
            try container.encode(Kind.application, forKey: .kind)
            try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
            try container.encodeIfPresent(displayID, forKey: .displayID)
        }
    }
}

/// Video codec selection for Capture planning; reuses `RecordVideoCodec` (`hevc`, `h264`, `proRes`).
public typealias RecordVideoCodecChoice = RecordVideoCodec

/// Channel routing choice for multi-input microphones (UX-290).
public enum RecordMicrophoneChannelMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case monoMix = "mono"
    case input1 = "1"
    case input2 = "2"
    case stereo = "stereo"

    public var id: Self { self }

    public var title: String {
        switch self {
        case .monoMix: "Mono — Mix"
        case .input1: "Input 1"
        case .input2: "Input 2"
        case .stereo: "Stereo"
        }
    }

    /// Number of recorded channels (`1` for mono/isolated input, `2` for stereo).
    public var outputChannelCount: Int {
        self == .stereo ? 2 : 1
    }

    /// Optional 0-based input channel index to isolate on multi-input audio interfaces.
    public var selectedInputChannelIndex: Int? {
        switch self {
        case .input1: 0
        case .input2: 1
        case .monoMix, .stereo: nil
        }
    }
}

/// Pure readiness summary formatter shared by Capture UI and unit tests (UX-109).
public enum RecordReadinessSummary {
    /// Formats `"Ready · Take 1 · About 55 MB/min · Over 10 hours left"`.
    public static func consequenceLine(
        takeNumber: Int,
        estimatedBytesPerMinute: Int64,
        minutesRemaining: Double?
    ) -> String {
        let rateText = ByteCountFormatter.string(fromByteCount: max(0, estimatedBytesPerMinute), countStyle: .file)
        var parts = [
            "Ready",
            "Take \(max(1, takeNumber))",
            "About \(rateText)/min",
        ]
        if let minutesRemaining {
            parts.append(minutesLeftText(minutesRemaining))
        }
        return parts.joined(separator: " · ")
    }

    public static func minutesLeftText(_ minutesLeft: Double) -> String {
        if !minutesLeft.isFinite { return "No size limit" }
        if minutesLeft >= 600 { return "Over 10 hours left" }
        if minutesLeft >= 120 { return "\(Int(minutesLeft / 60)) hours left" }
        return "\(max(0, Int(minutesLeft))) min left"
    }
}

/// Errors thrown while planning a Capture take or constructing a live capture configuration from a plan.
public enum RecordPlanError: LocalizedError, Equatable, Sendable {
    case noSourcesSelected
    case invalidScreenFrameRate(Int)
    case invalidScreenTarget(String)
    case invalidDimensions(String)
    case unknownLayout(String)

    public var errorDescription: String? {
        switch self {
        case .noSourcesSelected:
            return "No capture sources selected: choose at least a camera, microphone, or screen."
        case let .invalidScreenFrameRate(fps):
            return "Unsupported screen frame rate \(fps) fps: supported values are 30 and 60."
        case let .invalidScreenTarget(detail):
            return "Invalid screen target: \(detail)"
        case let .invalidDimensions(detail):
            return "Invalid capture dimensions: \(detail)"
        case let .unknownLayout(layoutID):
            let known = CompositeLayout.builtIn.map(\.id).joined(separator: ", ")
            return "Unknown layout '\(layoutID)': built-in layouts are \(known)."
        }
    }
}

/// Pure, serializable setup choices for a Capture take, shared by the app UI and CLI.
public struct RecordPlanSettings: Codable, Equatable, Sendable {
    public var cameraDeviceID: String?
    public var microphoneDeviceID: String?
    public var screen: RecordScreenChoice?
    public var systemAudio: Bool
    public var separateVoiceFile: Bool
    public var cameraCodec: RecordVideoCodecChoice
    public var screenCodec: RecordVideoCodecChoice
    public var screenFrameRate: Int
    public var screenFullRetina: Bool
    /// Whether ScreenCaptureKit embeds the system cursor in `screen.mov` (defaults to `true`;
    /// may be set `false` when recording a Stage 4 pointer log for crisp re-rendered cursors/zoom).
    public var showsCursor: Bool
    /// Whether live capture writes a Stage 4 pointer-position NDJSON sidecar (`pointer.ndjson`).
    public var recordPointerLog: Bool
    public var backgroundPath: String?
    public var contentPaths: [String]
    public var copyAttachments: Bool
    public var layoutID: String
    public var sessionsFolder: URL
    public var name: String
    /// Channel routing mode for multi-input microphones (default `.monoMix`; UX-290).
    public var microphoneChannelMode: RecordMicrophoneChannelMode
    /// Per-device HDR (HLG) camera preference (default `false` for 8-bit SDR; UX-290).
    public var cameraHDR: Bool

    public init(
        cameraDeviceID: String? = nil,
        microphoneDeviceID: String? = nil,
        screen: RecordScreenChoice? = nil,
        systemAudio: Bool = false,
        separateVoiceFile: Bool = false,
        cameraCodec: RecordVideoCodecChoice = .hevc,
        screenCodec: RecordVideoCodecChoice = .hevc,
        screenFrameRate: Int = 30,
        screenFullRetina: Bool = false,
        showsCursor: Bool = true,
        recordPointerLog: Bool = false,
        backgroundPath: String? = nil,
        contentPaths: [String] = [],
        copyAttachments: Bool = false,
        layoutID: String = "presenter",
        sessionsFolder: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Movies/Lutty", isDirectory: true),
        name: String = RecordTakeNaming.defaultSessionName,
        microphoneChannelMode: RecordMicrophoneChannelMode = .monoMix,
        cameraHDR: Bool = false
    ) {
        self.cameraDeviceID = cameraDeviceID
        self.microphoneDeviceID = microphoneDeviceID
        self.screen = screen
        self.systemAudio = systemAudio
        self.separateVoiceFile = separateVoiceFile
        self.cameraCodec = cameraCodec
        self.screenCodec = screenCodec
        self.screenFrameRate = screenFrameRate
        self.screenFullRetina = screenFullRetina
        self.showsCursor = showsCursor
        self.recordPointerLog = recordPointerLog
        self.backgroundPath = backgroundPath
        self.contentPaths = contentPaths
        self.copyAttachments = copyAttachments
        self.layoutID = layoutID
        self.sessionsFolder = sessionsFolder
        self.name = name
        self.microphoneChannelMode = microphoneChannelMode
        self.cameraHDR = cameraHDR
    }

    private enum CodingKeys: String, CodingKey {
        case cameraDeviceID, microphoneDeviceID, screen, systemAudio, separateVoiceFile
        case cameraCodec, screenCodec, screenFrameRate, screenFullRetina, showsCursor, recordPointerLog
        case backgroundPath, contentPaths, copyAttachments, layoutID, sessionsFolder, name
        case microphoneChannelMode, cameraHDR
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.cameraDeviceID = try container.decodeIfPresent(String.self, forKey: .cameraDeviceID)
        self.microphoneDeviceID = try container.decodeIfPresent(String.self, forKey: .microphoneDeviceID)
        self.screen = try container.decodeIfPresent(RecordScreenChoice.self, forKey: .screen)
        self.systemAudio = try container.decode(Bool.self, forKey: .systemAudio)
        self.separateVoiceFile = try container.decode(Bool.self, forKey: .separateVoiceFile)
        self.cameraCodec = try container.decode(RecordVideoCodecChoice.self, forKey: .cameraCodec)
        self.screenCodec = try container.decode(RecordVideoCodecChoice.self, forKey: .screenCodec)
        self.screenFrameRate = try container.decode(Int.self, forKey: .screenFrameRate)
        self.screenFullRetina = try container.decode(Bool.self, forKey: .screenFullRetina)
        self.showsCursor = try container.decodeIfPresent(Bool.self, forKey: .showsCursor) ?? true
        self.recordPointerLog = try container.decodeIfPresent(Bool.self, forKey: .recordPointerLog) ?? false
        self.backgroundPath = try container.decodeIfPresent(String.self, forKey: .backgroundPath)
        self.contentPaths = try container.decode([String].self, forKey: .contentPaths)
        self.copyAttachments = try container.decode(Bool.self, forKey: .copyAttachments)
        self.layoutID = try container.decode(String.self, forKey: .layoutID)
        self.sessionsFolder = try container.decode(URL.self, forKey: .sessionsFolder)
        self.name = try container.decode(String.self, forKey: .name)
        self.microphoneChannelMode = try container.decodeIfPresent(RecordMicrophoneChannelMode.self, forKey: .microphoneChannelMode) ?? .monoMix
        self.cameraHDR = try container.decodeIfPresent(Bool.self, forKey: .cameraHDR) ?? false
    }
}

/// Role of an external media attachment linked to a Capture session.
public enum RecordAttachmentRole: String, Codable, CaseIterable, Hashable, Sendable {
    case background
    case content
}

/// Planned attachment file (background or content clip/image) with observed existence flag.
public struct RecordPlannedAttachment: Codable, Equatable, Hashable, Sendable {
    public let role: RecordAttachmentRole
    public let path: String
    public let exists: Bool
    public let willCopy: Bool

    public init(role: RecordAttachmentRole, path: String, exists: Bool, willCopy: Bool = false) {
        self.role = role
        self.path = path
        self.exists = exists
        self.willCopy = willCopy
    }
}

/// One media file that a Capture take is planned to write.
public struct RecordPlannedFile: Codable, Equatable, Sendable {
    public let fileName: String
    public let kind: RecordStreamKind
    public let codec: String
    public let width: Int?
    public let height: Int?
    public let frameRate: Double?
    public let audioDescription: String?
    public let estimatedBytesPerMinute: Int64

    public init(
        fileName: String,
        kind: RecordStreamKind,
        codec: String,
        width: Int? = nil,
        height: Int? = nil,
        frameRate: Double? = nil,
        audioDescription: String? = nil,
        estimatedBytesPerMinute: Int64
    ) {
        self.fileName = fileName
        self.kind = kind
        self.codec = codec
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.audioDescription = audioDescription
        self.estimatedBytesPerMinute = estimatedBytesPerMinute
    }
}

/// `/Volumes`-safe free disk space helper shared across Capture App and CLI.
///
/// Prevents unmounted `/Volumes/<name>` targets from silently falling back to the boot disk,
/// avoids APFS purgeable snapshot over-reporting via `.volumeAvailableCapacityKey`, and falls
/// back to POSIX `statvfs` on ExFAT/FAT32/SMB volumes where `URLResourceValues` returns `nil`.
public enum RecordDiskSpace {
    /// Returns `true` when `url` targets an unmounted `/Volumes/<name>...` or `/System/Volumes/<name>...`
    /// path, a dangling volume symlink, or a stale local directory left under `/Volumes/<name>`.
    public static func isVolumeMissing(for url: URL) -> Bool {
        if VolumeSpace.isUnmountedVolumePath(url) {
            return true
        }
        let standardized = url.standardizedFileURL
        let components = standardized.pathComponents
        guard components.count >= 3,
              components[0] == "/",
              components[1] == "Volumes" else {
            return false
        }
        let volumeRoot = URL(fileURLWithPath: "/Volumes/\(components[2])", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: volumeRoot.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return true
        }

        // Distinguish a real mount point (or macOS's boot-volume symlink inside `/Volumes`)
        // from a stale local directory created on the boot disk under `/Volumes/<name>`.
        var linkInfo = stat()
        let isSymlink = volumeRoot.path.withCString { cPath in
            Darwin.lstat(cPath, &linkInfo) == 0 && (linkInfo.st_mode & S_IFMT) == S_IFLNK
        }
        if isSymlink {
            return false
        }

        var rootStat = statfs()
        let hasRootStat = volumeRoot.path.withCString { statfs($0, &rootStat) == 0 }
        guard hasRootStat else {
            return true
        }
        var volumesStat = statfs()
        let hasVolumesStat = "/Volumes".withCString { statfs($0, &volumesStat) == 0 }
        if hasVolumesStat {
            let rootMount = withUnsafeBytes(of: rootStat.f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            let volumesMount = withUnsafeBytes(of: volumesStat.f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if rootMount == volumesMount {
                return true
            }
        }
        return false
    }

    /// Returns conservative available bytes (excluding APFS purgeable space) for the volume hosting `url`,
    /// or `nil` if `url` targets a missing `/Volumes/<name>` mount or cannot be queried.
    /// Reuses `VolumeSpace.nearestExistingAncestor` for mount-boundary and symlink traversal, while
    /// intentionally avoiding `.volumeAvailableCapacityForImportantUsageKey` (APFS purgeable space) and
    /// adding a POSIX `statvfs` fallback for ExFAT/FAT32/SMB volumes.
    public static func availableBytes(near url: URL) -> Int64? {
        guard url.isFileURL else { return nil }
        guard !isVolumeMissing(for: url),
              let probe = VolumeSpace.nearestExistingAncestor(for: url),
              probe.path != "/Volumes" else {
            return nil
        }

        if let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let available = values.volumeAvailableCapacity {
            return Int64(available)
        }

        var vfs = statvfs()
        let rc = probe.path.withCString { statvfs($0, &vfs) }
        guard rc == 0 else { return nil }
        let blockSize = UInt64(vfs.f_frsize > 0 ? vfs.f_frsize : vfs.f_bsize)
        let availableBlocks = UInt64(vfs.f_bavail)
        let (bytes, overflow) = availableBlocks.multipliedReportingOverflow(by: blockSize)
        if overflow || bytes > UInt64(Int64.max) {
            return Int64.max
        }
        return Int64(bytes)
    }
}

/// Disk space safety thresholds for active Capture recordings (warn at 10 min, stop cleanly at 1 min).
public enum RecordDiskSafety {
    public static let warnMinutes: Double = 10.0
    public static let stopMinutes: Double = 1.0

    public enum Status: String, Codable, CaseIterable, Hashable, Sendable {
        case ok
        case warn
        case stop
    }

    public static func status(minutesRemaining: Double) -> Status {
        guard minutesRemaining.isFinite else {
            return minutesRemaining > 0 ? .ok : .stop
        }
        if minutesRemaining <= stopMinutes {
            return .stop
        }
        if minutesRemaining <= warnMinutes {
            return .warn
        }
        return .ok
    }
}

/// Resolved Capture plan describing the session folder, next take, files, bitrate estimate, attachments, and warnings.
public struct RecordPlan: Codable, Equatable, Sendable {
    public let name: String
    public let sessionFolder: URL
    public let nextTakeNumber: Int
    public let takeFolderName: String
    public let files: [RecordPlannedFile]
    public let estimatedBytesPerMinute: Int64
    public let attachments: [RecordPlannedAttachment]
    public let layoutID: String
    public let warnings: [String]
    public let settings: RecordPlanSettings

    public init(
        name: String,
        sessionFolder: URL,
        nextTakeNumber: Int,
        takeFolderName: String,
        files: [RecordPlannedFile],
        estimatedBytesPerMinute: Int64,
        attachments: [RecordPlannedAttachment],
        layoutID: String,
        warnings: [String],
        settings: RecordPlanSettings
    ) {
        self.name = name
        self.sessionFolder = sessionFolder
        self.nextTakeNumber = nextTakeNumber
        self.takeFolderName = takeFolderName
        self.files = files
        self.estimatedBytesPerMinute = estimatedBytesPerMinute
        self.attachments = attachments
        self.layoutID = layoutID
        self.warnings = warnings
        self.settings = settings
    }

    /// Estimated recording time remaining in minutes given free disk space in bytes.
    public func recordingMinutesRemaining(freeBytes: Int64) -> Double {
        guard freeBytes > 0 else { return 0.0 }
        guard estimatedBytesPerMinute > 0 else { return .infinity }
        return Double(freeBytes) / Double(estimatedBytesPerMinute)
    }

    /// Builds a `RecordLiveCaptureConfiguration` matching this plan for `RecordLiveCaptureCoordinator`.
    public func liveCaptureConfiguration(
        id: UUID = UUID(),
        createdAt: Date? = Date(),
        clockKind: RecordClock.Kind = .hostMonotonic,
        createSessionDirectory: Bool = true,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(15),
        cameraSourceDevice: RecordDeviceMetadata? = nil,
        microphoneSourceDevice: RecordDeviceMetadata? = nil,
        screenSourceDevice: RecordDeviceMetadata? = nil
    ) throws -> RecordLiveCaptureConfiguration {
        guard !files.isEmpty else {
            throw RecordPlanError.noSourcesSelected
        }

        let cameraFile = files.first { $0.kind == .camera }
        let micFile = files.first { $0.kind == .microphone }
        let screenFile = files.first { $0.kind == .screen }

        let micID = RecordPlanner.trimmedNonEmpty(settings.microphoneDeviceID)
        let cameraID = RecordPlanner.trimmedNonEmpty(settings.cameraDeviceID)

        let micChannels = settings.microphoneChannelMode.outputChannelCount
        let micBitRate = micChannels >= 2 ? RecordPlanner.systemAudioAACBitRate : RecordPlanner.microphoneAACBitRate

        let cameraConfig: RecordCaptureVideoConfig?
        if let cameraFile {
            guard let width = cameraFile.width, let height = cameraFile.height, width > 0, height > 0 else {
                throw RecordPlanError.invalidDimensions("Planned camera stream is missing positive dimensions.")
            }
            let embeddedMic: RecordCaptureEmbeddedAudioConfig?
            if micID != nil {
                embeddedMic = RecordCaptureEmbeddedAudioConfig(
                    content: .microphone,
                    codec: .aac,
                    sampleRate: RecordPlanner.audioSampleRate,
                    channels: micChannels,
                    bitRate: micBitRate,
                    duplicateOf: micFile != nil ? .microphone : nil
                )
            } else {
                embeddedMic = nil
            }
            let cameraBitRate = RecordPlanner.targetVideoBitRate(
                width: width,
                height: height,
                frameRate: cameraFile.frameRate ?? RecordPlanner.defaultCameraFrameRate,
                codec: settings.cameraCodec
            )
            cameraConfig = RecordCaptureVideoConfig(
                width: width,
                height: height,
                codec: settings.cameraCodec,
                nominalFrameRate: cameraFile.frameRate,
                colorSpace: .deviceNative,
                isVariableFrameRate: false,
                fileName: cameraFile.fileName,
                fragmentInterval: CMTime(value: 6, timescale: 1),
                sourceDevice: cameraSourceDevice,
                embeddedAudio: embeddedMic,
                averageBitRate: cameraBitRate,
                maxKeyFrameIntervalSeconds: 2.0,
                backpressurePolicy: .dropWhenNotReady,
                preferHDR: settings.cameraHDR
            )
        } else {
            cameraConfig = nil
        }

        let microphoneConfig: RecordCaptureAudioConfig?
        if let micFile {
            microphoneConfig = RecordCaptureAudioConfig(
                sampleRate: RecordPlanner.audioSampleRate,
                channels: micChannels,
                fileName: micFile.fileName,
                sourceDevice: microphoneSourceDevice,
                selectedInputChannel: settings.microphoneChannelMode.selectedInputChannelIndex
            )
        } else {
            microphoneConfig = nil
        }

        let screenConfig: RecordCaptureVideoConfig?
        let screenOptions: RecordScreenCaptureOptions?
        if let screenFile, let screenChoice = settings.screen {
            guard let width = screenFile.width, let height = screenFile.height, width > 0, height > 0 else {
                throw RecordPlanError.invalidDimensions("Planned screen stream is missing positive dimensions.")
            }
            let embeddedSystemAudio: RecordCaptureEmbeddedAudioConfig? = settings.systemAudio
                ? RecordCaptureEmbeddedAudioConfig(
                    content: .systemAudio,
                    codec: .aac,
                    sampleRate: RecordPlanner.audioSampleRate,
                    channels: RecordPlanner.systemAudioChannels,
                    bitRate: RecordPlanner.systemAudioAACBitRate
                )
                : nil
            let screenBitRate = RecordPlanner.targetVideoBitRate(
                width: width,
                height: height,
                frameRate: screenFile.frameRate ?? Double(settings.screenFrameRate),
                codec: settings.screenCodec
            )
            screenConfig = RecordCaptureVideoConfig(
                width: width,
                height: height,
                codec: settings.screenCodec,
                nominalFrameRate: screenFile.frameRate,
                colorSpace: .sRGB,
                isVariableFrameRate: true,
                fileName: screenFile.fileName,
                fragmentInterval: CMTime(value: 6, timescale: 1),
                sourceDevice: screenSourceDevice ?? screenChoice.captureTarget.fallbackDeviceMetadata,
                embeddedAudio: embeddedSystemAudio,
                averageBitRate: screenBitRate,
                maxKeyFrameIntervalSeconds: 2.0,
                backpressurePolicy: .dropWhenNotReady
            )
            screenOptions = RecordScreenCaptureOptions(
                target: screenChoice.captureTarget,
                maxLongEdgePixels: settings.screenFullRetina ? nil : RecordPlanner.maxCappedScreenLongEdge,
                frameRate: Double(settings.screenFrameRate),
                showsCursor: settings.showsCursor,
                capturesSystemAudio: settings.systemAudio,
                excludesCurrentProcessAudio: true,
                audioSampleRate: RecordPlanner.audioSampleRate,
                audioChannels: RecordPlanner.systemAudioChannels,
                colorSpace: .sRGB,
                operationTimeout: operationTimeout,
                preferYCbCrPixelFormat: settings.screenCodec != .proRes
            )
        } else {
            screenConfig = nil
            screenOptions = nil
        }

        return RecordLiveCaptureConfiguration(
            sessionDirectory: sessionFolder,
            name: name,
            id: id,
            createdAt: createdAt,
            clockKind: clockKind,
            createSessionDirectory: createSessionDirectory,
            camera: cameraConfig,
            cameraDeviceID: cameraConfig != nil ? cameraID : nil,
            microphone: microphoneConfig,
            microphoneDeviceID: (microphoneConfig != nil || cameraConfig?.embeddedAudio != nil) ? micID : nil,
            microphoneSelectedInputChannel: (microphoneConfig != nil || cameraConfig?.embeddedAudio != nil)
                ? settings.microphoneChannelMode.selectedInputChannelIndex
                : nil,
            screen: screenConfig,
            screenOptions: screenOptions,
            permissionPolicy: permissionPolicy,
            operationTimeout: operationTimeout,
            videoBufferCapacity: RecordLiveCaptureConfiguration.liveVideoBufferCapacity,
            audioBufferCapacity: 4096,
            dropOldestVideoFramesWhenFull: true,
            layoutID: layoutID,
            attachments: attachments,
            copyAttachments: settings.copyAttachments,
            pointerLogConfiguration: settings.recordPointerLog ? RecordPointerSamplingConfiguration() : nil
        )
    }
}

/// Pure Capture planner: turns `RecordPlanSettings` and optional device metadata into a `RecordPlan`.
///
/// Bitrate model (linear in `width × height × fps`):
/// - HEVC:   `0.10` bits per pixel per frame (~6.2 Mbps at 1080p30, ~24.9 Mbps at 4K30)
/// - H.264:  `0.15` bits per pixel per frame (~9.3 Mbps at 1080p30, ~37.3 Mbps at 4K30)
/// - ProRes: `1.60` bits per pixel per frame (~99.5 Mbps at 1080p30, ~398 Mbps at 4K30)
/// - Embedded microphone AAC: 128 kbps (48 kHz mono)
/// - Embedded system audio AAC: 192 kbps (48 kHz stereo)
/// - Standalone `voice.wav`: 48 kHz mono 32-bit float PCM (matching `RecordCaptureWriter`)
public enum RecordPlanner {
    /// Default assumed camera capture width when device metadata is unavailable.
    public static let defaultCameraWidth = 1920
    /// Default assumed camera capture height when device metadata is unavailable.
    public static let defaultCameraHeight = 1080
    /// Default assumed camera capture frame rate when device metadata is unavailable.
    public static let defaultCameraFrameRate: Double = 30
    /// Default assumed screen capture width when screen target pixel dimensions are unavailable.
    public static let defaultScreenWidth = 1920
    /// Default assumed screen capture height when screen target pixel dimensions are unavailable.
    public static let defaultScreenHeight = 1080
    /// Maximum long-edge pixels when `screenFullRetina` is `false` (4K cap).
    public static let maxCappedScreenLongEdge = 3840

    public static let audioSampleRate: Double = 48_000
    public static let microphoneChannels = 1
    public static let systemAudioChannels = 2
    public static let microphoneAACBitRate = 128_000
    public static let systemAudioAACBitRate = 192_000
    public static let voiceWAVBytesPerSample = 4 // 32-bit float linear PCM (AVAudioFormat standard)

    /// Bits per pixel per frame used by the linear video bitrate model.
    public static func bitsPerPixelPerFrame(for codec: RecordVideoCodecChoice) -> Double {
        switch codec {
        case .hevc:
            return 0.10
        case .h264:
            return 0.15
        case .proRes:
            return 1.60
        }
    }

    /// Target video bitrate in bits per second for compressed codecs (`.hevc`, `.h264`), matching
    /// `estimatedVideoBytesPerMinute` and clamped to sensible encoder bounds. Returns `nil` for `.proRes`.
    public static func targetVideoBitRate(
        width: Int,
        height: Int,
        frameRate: Double,
        codec: RecordVideoCodecChoice
    ) -> Int? {
        guard codec != .proRes else { return nil }
        guard width > 0, height > 0, frameRate.isFinite, frameRate > 0 else { return nil }
        let rawBPS = Double(width) * Double(height) * frameRate * bitsPerPixelPerFrame(for: codec)
        guard rawBPS.isFinite, rawBPS > 0 else { return nil }
        let clamped = min(max(rawBPS.rounded(), 500_000), 150_000_000)
        return Int(clamped)
    }

    /// Video-only storage estimate in bytes per minute, scaling linearly with `width × height × frameRate`.
    public static func estimatedVideoBytesPerMinute(
        width: Int,
        height: Int,
        frameRate: Double,
        codec: RecordVideoCodecChoice
    ) -> Int64 {
        guard width > 0, height > 0, frameRate.isFinite, frameRate > 0 else { return 0 }
        let bitsPerSecond = Double(width) * Double(height) * frameRate * bitsPerPixelPerFrame(for: codec)
        let bytesPerMinute = (bitsPerSecond * 60.0 / 8.0).rounded()
        guard bytesPerMinute.isFinite, bytesPerMinute > 0 else { return 0 }
        return Int64(min(bytesPerMinute, Double(Int64.max)))
    }

    /// Compressed audio estimate in bytes per minute for a given bitrate in bits per second.
    public static func estimatedCompressedAudioBytesPerMinute(bitRate: Int) -> Int64 {
        guard bitRate > 0 else { return 0 }
        return Int64(bitRate) * 60 / 8
    }

    /// Uncompressed linear PCM WAV estimate in bytes per minute.
    public static func estimatedPCMBytesPerMinute(
        sampleRate: Double = audioSampleRate,
        channels: Int = microphoneChannels,
        bytesPerSample: Int = voiceWAVBytesPerSample
    ) -> Int64 {
        guard sampleRate.isFinite, sampleRate > 0, channels > 0, bytesPerSample > 0 else { return 0 }
        let bytesPerMinute = (sampleRate * Double(channels) * Double(bytesPerSample) * 60.0).rounded()
        guard bytesPerMinute.isFinite, bytesPerMinute > 0 else { return 0 }
        return Int64(min(bytesPerMinute, Double(Int64.max)))
    }

    /// Purely computes the Capture plan for the given settings and optional discovered device info.
    public static func plan(
        _ settings: RecordPlanSettings,
        camera: RecordCaptureDeviceDescriptor? = nil,
        screenPixelSize: RecordScreenPixelSize? = nil,
        existingTakeNumbers: [Int] = [],
        date: Date = Date(),
        timeZone: TimeZone = .current,
        fileExists: ((String) -> Bool)? = nil
    ) throws -> RecordPlan {
        let cameraID = trimmedNonEmpty(settings.cameraDeviceID)
        let micID = trimmedNonEmpty(settings.microphoneDeviceID)
        let screenChoice = settings.screen

        guard cameraID != nil || micID != nil || screenChoice != nil else {
            throw RecordPlanError.noSourcesSelected
        }

        guard settings.screenFrameRate == 30 || settings.screenFrameRate == 60 else {
            throw RecordPlanError.invalidScreenFrameRate(settings.screenFrameRate)
        }

        if case let .application(bundleIdentifier, _) = screenChoice {
            guard trimmedNonEmpty(bundleIdentifier) != nil else {
                throw RecordPlanError.invalidScreenTarget("Application target requires a non-empty bundleIdentifier.")
            }
        }

        // Validate layout against the built-in Composite layouts.
        guard CompositeLayout.builtIn(id: settings.layoutID) != nil else {
            throw RecordPlanError.unknownLayout(settings.layoutID)
        }

        var warnings: [String] = []
        var files: [RecordPlannedFile] = []

        let sanitizedName = RecordTakeNaming.sanitizedSessionName(settings.name)
        let sessionFolderName = RecordTakeNaming.sessionFolderName(
            name: settings.name,
            date: date,
            timeZone: timeZone
        )
        let sessionFolder = settings.sessionsFolder.appendingPathComponent(sessionFolderName, isDirectory: true)
        let highestExistingTake = existingTakeNumbers.filter { $0 >= 1 }.max() ?? 0
        let nextTakeNumber = highestExistingTake + 1
        let takeFolderName = try RecordTakeNaming.takeFolderName(for: nextTakeNumber)

        // Camera stream (carries embedded microphone AAC when a microphone is also selected).
        if cameraID != nil {
            let width: Int
            let height: Int
            let fps: Double
            let hasNativeSize: Bool
            if let camera,
               let activeW = camera.activeWidth, activeW > 0,
               let activeH = camera.activeHeight, activeH > 0 {
                width = activeW
                height = activeH
                hasNativeSize = true
            } else {
                width = defaultCameraWidth
                height = defaultCameraHeight
                hasNativeSize = false
            }

            let hasNativeRate: Bool
            if let camera, let activeRate = camera.activeFrameRate, activeRate.isFinite, activeRate > 0 {
                fps = activeRate
                hasNativeRate = true
            } else {
                fps = defaultCameraFrameRate
                hasNativeRate = false
            }

            if camera == nil {
                warnings.append(
                    "Camera device metadata unavailable; using default \(width)×\(height) at \(Int(fps.rounded())) fps for estimates."
                )
            } else if !hasNativeSize && !hasNativeRate {
                warnings.append(
                    "Camera '\(camera!.name)' active format unavailable; using default \(width)×\(height) at \(Int(fps.rounded())) fps for estimates."
                )
            } else if !hasNativeSize {
                warnings.append(
                    "Camera '\(camera!.name)' active resolution unavailable; using default \(width)×\(height) for estimates."
                )
            } else if !hasNativeRate {
                warnings.append(
                    "Camera '\(camera!.name)' active frame rate unavailable; using default \(Int(fps.rounded())) fps for estimates."
                )
            }
            if let camera, !camera.isConnected {
                warnings.append("Camera '\(camera.name)' is currently disconnected.")
            }

            let videoBytes = estimatedVideoBytesPerMinute(
                width: width,
                height: height,
                frameRate: fps,
                codec: settings.cameraCodec
            )
            let micChannels = settings.microphoneChannelMode.outputChannelCount
            let micBitRate = micChannels >= 2 ? systemAudioAACBitRate : microphoneAACBitRate
            let micChannelLabel = micChannels >= 2 ? "stereo" : "mono"
            let audioBytes: Int64
            let audioDesc: String?
            if micID != nil {
                audioBytes = estimatedCompressedAudioBytesPerMinute(bitRate: micBitRate)
                if settings.separateVoiceFile {
                    audioDesc = "AAC 48 kHz \(micChannelLabel) (duplicate of voice.wav)"
                } else {
                    audioDesc = "AAC 48 kHz \(micChannelLabel) (microphone)"
                }
            } else {
                audioBytes = 0
                audioDesc = nil
            }
            files.append(
                RecordPlannedFile(
                    fileName: RecordStreamKind.camera.defaultFileName,
                    kind: .camera,
                    codec: settings.cameraCodec.rawValue,
                    width: width,
                    height: height,
                    frameRate: fps,
                    audioDescription: audioDesc,
                    estimatedBytesPerMinute: videoBytes + audioBytes
                )
            )
        }

        // Screen stream (carries embedded system audio AAC when systemAudio is enabled).
        if screenChoice != nil {
            let resolvedSize: RecordScreenPixelSize
            if let screenPixelSize {
                guard screenPixelSize.width > 0, screenPixelSize.height > 0 else {
                    throw RecordPlanError.invalidDimensions(
                        "Screen pixel size must be positive, got \(screenPixelSize.width)×\(screenPixelSize.height)."
                    )
                }
                let maxEdge = settings.screenFullRetina ? nil : maxCappedScreenLongEdge
                resolvedSize = try RecordScreenCaptureSizing.resolvedPixelSize(
                    sourceWidthPoints: Double(screenPixelSize.width),
                    sourceHeightPoints: Double(screenPixelSize.height),
                    pointPixelScale: 1.0,
                    maxLongEdgePixels: maxEdge
                )
                if settings.screenFullRetina, max(resolvedSize.width, resolvedSize.height) > maxCappedScreenLongEdge {
                    warnings.append(
                        "Full-Retina screen capture at \(resolvedSize.width)×\(resolvedSize.height) produces significantly larger files than the 4K cap."
                    )
                }
            } else {
                resolvedSize = RecordScreenPixelSize(width: defaultScreenWidth, height: defaultScreenHeight)
                warnings.append(
                    "Screen resolution unavailable; using default \(defaultScreenWidth)×\(defaultScreenHeight) for estimates."
                )
            }

            let fps = Double(settings.screenFrameRate)
            let videoBytes = estimatedVideoBytesPerMinute(
                width: resolvedSize.width,
                height: resolvedSize.height,
                frameRate: fps,
                codec: settings.screenCodec
            )
            let audioBytes: Int64
            let audioDesc: String?
            if settings.systemAudio {
                audioBytes = estimatedCompressedAudioBytesPerMinute(bitRate: systemAudioAACBitRate)
                audioDesc = "AAC 48 kHz stereo (system audio)"
            } else {
                audioBytes = 0
                audioDesc = nil
            }
            files.append(
                RecordPlannedFile(
                    fileName: RecordStreamKind.screen.defaultFileName,
                    kind: .screen,
                    codec: settings.screenCodec.rawValue,
                    width: resolvedSize.width,
                    height: resolvedSize.height,
                    frameRate: fps,
                    audioDescription: audioDesc,
                    estimatedBytesPerMinute: videoBytes + audioBytes
                )
            )
        } else if settings.systemAudio {
            warnings.append("System audio requires a screen source and will not be recorded.")
        }

        // Standalone microphone file (`voice.wav`):
        // Written when `separateVoiceFile` is true, OR whenever microphone is selected without a camera
        // (since `RecordCaptureWriter` writes standalone microphone audio as linear-PCM `voice.wav`).
        if micID != nil {
            if settings.separateVoiceFile || cameraID == nil {
                let micChannels = settings.microphoneChannelMode.outputChannelCount
                let micChannelLabel = micChannels >= 2 ? "stereo" : "mono"
                let pcmBytes = estimatedPCMBytesPerMinute(channels: micChannels)
                files.append(
                    RecordPlannedFile(
                        fileName: RecordStreamKind.microphone.defaultFileName,
                        kind: .microphone,
                        codec: RecordAudioCodec.pcm.rawValue,
                        width: nil,
                        height: nil,
                        frameRate: nil,
                        audioDescription: "PCM 48 kHz \(micChannelLabel) 32-bit float (voice.wav)",
                        estimatedBytesPerMinute: pcmBytes
                    )
                )
            }
        } else if settings.separateVoiceFile {
            warnings.append("Separate voice.wav requested without a microphone; no voice file will be written.")
        }

        // Check attachments (pure via injected predicate, defaulting to FileManager).
        let checkExists = fileExists ?? { path in FileManager.default.fileExists(atPath: path) }
        var attachments: [RecordPlannedAttachment] = []
        if let background = trimmedNonEmpty(settings.backgroundPath) {
            let exists = checkExists(background)
            attachments.append(
                RecordPlannedAttachment(
                    role: .background,
                    path: background,
                    exists: exists,
                    willCopy: settings.copyAttachments
                )
            )
            if !exists {
                warnings.append("Background attachment file not found: \(background)")
            }
        }
        for rawPath in settings.contentPaths {
            guard let contentPath = trimmedNonEmpty(rawPath) else { continue }
            let exists = checkExists(contentPath)
            attachments.append(
                RecordPlannedAttachment(
                    role: .content,
                    path: contentPath,
                    exists: exists,
                    willCopy: settings.copyAttachments
                )
            )
            if !exists {
                warnings.append("Content attachment file not found: \(contentPath)")
            }
        }

        let totalBytesPerMinute = files.reduce(Int64(0)) { partial, file in
            let (sum, overflow) = partial.addingReportingOverflow(file.estimatedBytesPerMinute)
            return overflow ? Int64.max : sum
        }

        return RecordPlan(
            name: sanitizedName,
            sessionFolder: sessionFolder,
            nextTakeNumber: nextTakeNumber,
            takeFolderName: takeFolderName,
            files: files,
            estimatedBytesPerMinute: totalBytesPerMinute,
            attachments: attachments,
            layoutID: settings.layoutID,
            warnings: warnings,
            settings: settings
        )
    }

    internal static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
