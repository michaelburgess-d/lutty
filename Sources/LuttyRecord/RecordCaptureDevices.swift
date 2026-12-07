import AVFoundation
import CoreAudio
import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

/// Authorization state for a Capture media stream.
public enum RecordCaptureAuthorizationStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted

    internal init(avStatus: AVAuthorizationStatus) {
        switch avStatus {
        case .notDetermined:
            self = .notDetermined
        case .authorized:
            self = .authorized
        case .denied:
            self = .denied
        case .restricted:
            self = .restricted
        @unknown default:
            self = .denied
        }
    }

    /// Unified display label across Camera, Microphone, and Screen (UX-110).
    public var displayTitle: String {
        switch self {
        case .authorized: "Allowed"
        case .notDetermined: "Not yet allowed"
        case .denied: "Denied"
        case .restricted: "Restricted"
        }
    }

    /// Concise tooltip explanation for the permission state.
    public var tooltipDetail: String {
        switch self {
        case .authorized: "macOS has allowed Lutty to use this input."
        case .notDetermined: "Lutty hasn’t asked macOS yet."
        case .denied: "Denied in System Settings › Privacy & Security."
        case .restricted: "Restricted by system or Screen Time settings."
        }
    }
}

/// Policy controlling how the Capture adapter responds to `.notDetermined` stream permissions.
public enum RecordCapturePermissionPolicy: String, Codable, CaseIterable, Hashable, Sendable {
    /// Fail immediately with `.permissionDenied` unless authorization is already `.authorized`.
    case checkOnly
    /// Prompt for system authorization when status is `.notDetermined`, failing if not granted.
    case requestIfNeeded
}

/// Permission inspection and authorization request seam for Capture streams.
public protocol RecordCapturePermissionAuthorizer: Sendable {
    func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus
    func requestAccess(for stream: RecordStreamKind) async -> Bool
}

/// Live AVFoundation camera/microphone and CoreGraphics screen permission authorizer.
public struct SystemRecordCapturePermissionAuthorizer: RecordCapturePermissionAuthorizer {
    public init() {}

    public func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
        switch stream {
        case .camera:
            return RecordCaptureAuthorizationStatus(avStatus: AVCaptureDevice.authorizationStatus(for: .video))
        case .microphone:
            return RecordCaptureAuthorizationStatus(avStatus: AVCaptureDevice.authorizationStatus(for: .audio))
        case .screen:
            return CGPreflightScreenCaptureAccess() ? .authorized : .notDetermined
        }
    }

    public func requestAccess(for stream: RecordStreamKind) async -> Bool {
        switch stream {
        case .camera:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .microphone:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .screen:
            return CGRequestScreenCaptureAccess()
        }
    }
}

/// Serializable metadata describing a discovered camera or microphone capture device.
public struct RecordCaptureDeviceDescriptor: Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let kind: RecordStreamKind
    public let modelID: String?
    public let manufacturer: String?
    public let isDefault: Bool
    public let isConnected: Bool
    public let isExternal: Bool
    public let isContinuityCamera: Bool
    public let isDeskViewCamera: Bool
    /// Native active video width in pixels (populated for `.camera` devices when available).
    public let activeWidth: Int?
    /// Native active video height in pixels (populated for `.camera` devices when available).
    public let activeHeight: Int?
    /// Active or maximum supported frame rate for the device's active format (populated for `.camera` devices when available).
    public let activeFrameRate: Double?
    /// Real CoreAudio HAL input channel count (populated for `.microphone` devices when available; UX-290).
    public let inputChannelCount: Int?
    /// True when a `.camera` device advertises 10-bit HDR / HLG capture capability (UX-290).
    public let supportsHDR: Bool

    public init(
        id: String,
        name: String,
        kind: RecordStreamKind,
        modelID: String? = nil,
        manufacturer: String? = nil,
        isDefault: Bool = false,
        isConnected: Bool = true,
        isExternal: Bool = false,
        isContinuityCamera: Bool = false,
        isDeskViewCamera: Bool = false,
        activeWidth: Int? = nil,
        activeHeight: Int? = nil,
        activeFrameRate: Double? = nil,
        inputChannelCount: Int? = nil,
        supportsHDR: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.modelID = modelID
        self.manufacturer = manufacturer
        self.isDefault = isDefault
        self.isConnected = isConnected
        self.isExternal = isExternal
        self.isContinuityCamera = isContinuityCamera
        self.isDeskViewCamera = isDeskViewCamera
        self.activeWidth = activeWidth
        self.activeHeight = activeHeight
        self.activeFrameRate = activeFrameRate
        self.inputChannelCount = inputChannelCount
        self.supportsHDR = supportsHDR
    }

    /// True when a microphone exposes 2 or more hardware input channels and should show the `Channels` picker (UX-290).
    public var supportsMultiChannelRouting: Bool {
        kind == .microphone && (inputChannelCount ?? 1) >= 2
    }

    public var deviceMetadata: RecordDeviceMetadata {
        RecordDeviceMetadata(deviceID: id, displayName: name)
    }
}

/// Device discovery seam for enumerating camera and microphone devices.
public protocol RecordCaptureDeviceDiscovering: Sendable {
    func devices(for kind: RecordStreamKind) -> [RecordCaptureDeviceDescriptor]
}

public extension RecordCaptureDeviceDiscovering {
    func defaultDevice(for kind: RecordStreamKind) -> RecordCaptureDeviceDescriptor? {
        let all = devices(for: kind)
        return all.first(where: \.isDefault) ?? all.first
    }

    func device(withID id: String, for kind: RecordStreamKind) -> RecordCaptureDeviceDescriptor? {
        devices(for: kind).first { $0.id == id }
    }
}

/// Pure format descriptor used by `RecordCameraFormatScorer` for deterministic camera format selection.
public struct RecordCameraFormatCandidate: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let mediaSubType: FourCharCode
    public let minFrameRate: Double
    public let maxFrameRate: Double

    public init(
        width: Int,
        height: Int,
        mediaSubType: FourCharCode,
        minFrameRate: Double,
        maxFrameRate: Double
    ) {
        self.width = width
        self.height = height
        self.mediaSubType = mediaSubType
        self.minFrameRate = minFrameRate
        self.maxFrameRate = maxFrameRate
    }
}

/// Pure deterministic scorer for selecting native YCbCr, smooth-frame-rate camera formats
/// without reading mutable `AVCaptureDevice.activeFormat` or taking arbitrary first UVC MJPEG entries.
public enum RecordCameraFormatScorer {
    private struct ScoreKey: Comparable {
        let a: Int
        let b: Int
        let c: Int
        let d: Int
        let e: Int
        let f: Int
        let g: Int

        static func < (lhs: ScoreKey, rhs: ScoreKey) -> Bool {
            if lhs.a != rhs.a { return lhs.a < rhs.a }
            if lhs.b != rhs.b { return lhs.b < rhs.b }
            if lhs.c != rhs.c { return lhs.c < rhs.c }
            if lhs.d != rhs.d { return lhs.d < rhs.d }
            if lhs.e != rhs.e { return lhs.e < rhs.e }
            if lhs.f != rhs.f { return lhs.f < rhs.f }
            return lhs.g < rhs.g
        }
    }

    /// Selects the best native format index for device discovery / default planning,
    /// strongly preferring native YCbCr (`420v`/`420f`/`2vuy`/`yuvs`) at smooth frame rates (`>= preferredFrameRate`)
    /// and crisp HD resolutions (`1920×1080` / `1280×720`) over low-fps MJPEG or poisoned SD (`480×360`/`640×480`) formats.
    public static func selectBestNativeFormat(
        from candidates: [RecordCameraFormatCandidate],
        preferredMaxLongEdge: Int = 1920,
        preferredFrameRate: Double = 30,
        preferHDR: Bool = false
    ) -> Int? {
        let safeMaxEdge = max(2, preferredMaxLongEdge)
        let safePreferredFPS = (preferredFrameRate.isFinite && preferredFrameRate > 0) ? preferredFrameRate : 30.0

        var bestIndex: Int?
        var bestKey: ScoreKey?

        for (index, candidate) in candidates.enumerated() {
            guard candidate.width > 0,
                  candidate.height > 0,
                  candidate.maxFrameRate.isFinite,
                  candidate.maxFrameRate > 0 else {
                continue
            }

            let meetsFPS = candidate.maxFrameRate >= (safePreferredFPS - 0.5) ? 1 : 0
            let lowFPSScore = meetsFPS == 0 ? Int((candidate.maxFrameRate * 10.0).rounded()) : 0

            let longEdge = max(candidate.width, candidate.height)
            let resolutionTier: Int
            if longEdge >= 1280 && longEdge <= safeMaxEdge {
                resolutionTier = 3
            } else if longEdge > safeMaxEdge {
                resolutionTier = 2
            } else if longEdge >= 640 {
                resolutionTier = 1
            } else {
                resolutionTier = 0
            }

            let pixelScore = pixelFormatScore(candidate.mediaSubType, preferHDR: preferHDR)
            let pixels = candidate.width * candidate.height
            let resolutionScore = (longEdge <= safeMaxEdge) ? pixels : -pixels
            let exactFPS = (candidate.minFrameRate <= (safePreferredFPS + 0.5)
                && candidate.maxFrameRate >= (safePreferredFPS - 0.5)) ? 1 : 0
            let headroomFPS = Int((min(candidate.maxFrameRate, 120.0) * 10.0).rounded())

            let key = ScoreKey(
                a: meetsFPS,
                b: lowFPSScore,
                c: resolutionTier,
                d: pixelScore,
                e: resolutionScore,
                f: exactFPS,
                g: headroomFPS
            )
            if let currentBest = bestKey {
                if key > currentBest {
                    bestKey = key
                    bestIndex = index
                }
            } else {
                bestKey = key
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Selects the best format index matching a target capture size and optional target frame rate,
    /// strongly preferring exact `(targetWidth, targetHeight)` matches, `>= targetFrameRate`, and native YCbCr
    /// (`420v`/`420f`/`2vuy`/`yuvs`) over compressed MJPEG (`dmb1`) or `32BGRA`.
    public static func selectBestMatchingFormat(
        from candidates: [RecordCameraFormatCandidate],
        targetWidth: Int,
        targetHeight: Int,
        targetFrameRate: Double?,
        preferHDR: Bool = false
    ) -> Int? {
        let desiredFPS: Double
        if let targetFrameRate, targetFrameRate.isFinite, targetFrameRate > 0 {
            desiredFPS = targetFrameRate
        } else {
            desiredFPS = 30.0
        }

        var bestIndex: Int?
        var bestKey: ScoreKey?

        for (index, candidate) in candidates.enumerated() {
            guard candidate.width > 0,
                  candidate.height > 0,
                  candidate.maxFrameRate.isFinite,
                  candidate.maxFrameRate > 0 else {
                continue
            }

            let exactDimensions = (candidate.width == targetWidth && candidate.height == targetHeight) ? 1 : 0
            let meetsFPS = candidate.maxFrameRate >= (desiredFPS - 0.5) ? 1 : 0
            let exactFPSInRange = (candidate.minFrameRate <= (desiredFPS + 0.5)
                && candidate.maxFrameRate >= (desiredFPS - 0.5)) ? 1 : 0
            let lowFPSScore = meetsFPS == 0 ? Int((candidate.maxFrameRate * 10.0).rounded()) : 0
            let pixelScore = pixelFormatScore(candidate.mediaSubType, preferHDR: preferHDR)
            let dimCloseness = -(abs(candidate.width - targetWidth) + abs(candidate.height - targetHeight))
            let headroomFPS = Int((min(candidate.maxFrameRate, 120.0) * 10.0).rounded())

            let key = ScoreKey(
                a: exactDimensions,
                b: meetsFPS,
                c: exactFPSInRange,
                d: lowFPSScore,
                e: pixelScore,
                f: dimCloseness,
                g: headroomFPS
            )
            if let currentBest = bestKey {
                if key > currentBest {
                    bestKey = key
                    bestIndex = index
                }
            } else {
                bestKey = key
                bestIndex = index
            }
        }
        return bestIndex
    }

    public static func isHDRPixelFormat(_ subType: FourCharCode) -> Bool {
        subType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || subType == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    private static func pixelFormatScore(_ subType: FourCharCode, preferHDR: Bool) -> Int {
        switch subType {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            return preferHDR ? 430 : 350
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            return preferHDR ? 420 : 345
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return 400
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return 390
        case kCVPixelFormatType_422YpCbCr8:
            return 370
        case kCVPixelFormatType_422YpCbCr8_yuvs:
            return 360
        case kCVPixelFormatType_32BGRA:
            return 200
        case kCMVideoCodecType_JPEG_OpenDML,
             kCMVideoCodecType_JPEG:
            return 50
        default:
            return 100
        }
    }
}

/// Live AVFoundation camera and microphone discovery using non-deprecated macOS 14+ discovery sessions.
public struct SystemRecordCaptureDeviceDiscovery: RecordCaptureDeviceDiscovering {
    public init() {}

    public func devices(for kind: RecordStreamKind) -> [RecordCaptureDeviceDescriptor] {
        let discovered = Self.discoverAVCaptureDevices(for: kind)
        guard !discovered.isEmpty else { return [] }

        let defaultID: String?
        switch kind {
        case .camera:
            defaultID = AVCaptureDevice.default(for: .video)?.uniqueID
        case .microphone:
            defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
        case .screen:
            return []
        }

        return discovered.map { device in
            let activeFormatInfo: (width: Int?, height: Int?, frameRate: Double?)
            let supportsHDR: Bool
            let inputChannels: Int?
            if kind == .camera {
                activeFormatInfo = Self.activeVideoFormat(for: device)
                supportsHDR = Self.deviceSupportsHDR(device)
                inputChannels = nil
            } else if kind == .microphone {
                activeFormatInfo = (nil, nil, nil)
                supportsHDR = false
                inputChannels = Self.halInputChannelCount(forUID: device.uniqueID)
            } else {
                activeFormatInfo = (nil, nil, nil)
                supportsHDR = false
                inputChannels = nil
            }
            return RecordCaptureDeviceDescriptor(
                id: device.uniqueID,
                name: device.localizedName,
                kind: kind,
                modelID: device.modelID.isEmpty ? nil : device.modelID,
                manufacturer: device.manufacturer.isEmpty ? nil : device.manufacturer,
                isDefault: device.uniqueID == defaultID,
                isConnected: device.isConnected,
                isExternal: device.deviceType == .external,
                isContinuityCamera: device.deviceType == .continuityCamera,
                isDeskViewCamera: device.deviceType == .deskViewCamera,
                activeWidth: activeFormatInfo.width,
                activeHeight: activeFormatInfo.height,
                activeFrameRate: activeFormatInfo.frameRate,
                inputChannelCount: inputChannels,
                supportsHDR: supportsHDR
            )
        }
    }

    private static func deviceSupportsHDR(_ device: AVCaptureDevice) -> Bool {
        for format in device.formats {
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            if RecordCameraFormatScorer.isHDRPixelFormat(subType) {
                return true
            }
        }
        return false
    }

    /// Queries CoreAudio HAL for the real hardware input channel count of an audio device UID (UX-290).
    private static func halInputChannelCount(forUID uid: String) -> Int? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: CFString = uid as CFString
        var outSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let translateStatus = withUnsafePointer(to: &cfUID) { uidPtr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPtr,
                &outSize,
                &deviceID
            )
        }
        guard translateStatus == noErr, deviceID != kAudioObjectUnknown else { return nil }

        var streamConfigAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &streamConfigAddress, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return nil
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &streamConfigAddress, 0, nil, &dataSize, rawPtr) == noErr else {
            return nil
        }

        let bufferList = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        let totalChannels = bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
        return totalChannels > 0 ? totalChannels : nil
    }

    internal static func formatCandidates(for device: AVCaptureDevice) -> [RecordCameraFormatCandidate] {
        device.formats.map { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let validRanges = format.videoSupportedFrameRateRanges.filter {
                $0.minFrameRate.isFinite && $0.maxFrameRate.isFinite && $0.maxFrameRate > 0
            }
            let minFPS = validRanges.map(\.minFrameRate).min() ?? 0
            let maxFPS = validRanges.map(\.maxFrameRate).max() ?? 0
            return RecordCameraFormatCandidate(
                width: Int(dims.width),
                height: Int(dims.height),
                mediaSubType: subType,
                minFrameRate: minFPS,
                maxFrameRate: maxFPS
            )
        }
    }

    private static func activeVideoFormat(
        for device: AVCaptureDevice
    ) -> (width: Int?, height: Int?, frameRate: Double?) {
        let candidates = Self.formatCandidates(for: device)
        if let bestIndex = RecordCameraFormatScorer.selectBestNativeFormat(from: candidates) {
            let best = candidates[bestIndex]
            let frameRate: Double? = (best.maxFrameRate.isFinite && best.maxFrameRate > 0)
                ? best.maxFrameRate
                : nil
            return (best.width, best.height, frameRate)
        }

        let format = device.activeFormat
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let width: Int? = dims.width > 0 ? Int(dims.width) : nil
        let height: Int? = dims.height > 0 ? Int(dims.height) : nil

        let activeDuration = device.activeVideoMinFrameDuration
        let frameRate: Double?
        if activeDuration.isValid,
           activeDuration.isNumeric,
           !activeDuration.isIndefinite,
           activeDuration.timescale > 0,
           activeDuration.value > 0 {
            let computed = Double(activeDuration.timescale) / Double(activeDuration.value)
            if computed.isFinite, computed > 0 {
                frameRate = computed
            } else {
                frameRate = format.videoSupportedFrameRateRanges
                    .map(\.maxFrameRate)
                    .filter { $0.isFinite && $0 > 0 }
                    .max()
            }
        } else {
            frameRate = format.videoSupportedFrameRateRanges
                .map(\.maxFrameRate)
                .filter { $0.isFinite && $0 > 0 }
                .max()
        }
        return (width, height, frameRate)
    }

    internal static func resolveAVCaptureDevice(
        for kind: RecordStreamKind,
        deviceID: String?
    ) -> AVCaptureDevice? {
        let discovered = discoverAVCaptureDevices(for: kind)
        if let deviceID {
            return discovered.first { $0.uniqueID == deviceID }
        }
        let mediaType: AVMediaType
        switch kind {
        case .camera:
            mediaType = .video
        case .microphone:
            mediaType = .audio
        case .screen:
            return nil
        }
        if let defaultDevice = AVCaptureDevice.default(for: mediaType),
           let verified = discovered.first(where: { $0.uniqueID == defaultDevice.uniqueID }) {
            return verified
        }
        return discovered.first
    }

    private static func discoverAVCaptureDevices(for kind: RecordStreamKind) -> [AVCaptureDevice] {
        switch kind {
        case .camera:
            let session = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                mediaType: .video,
                position: .unspecified
            )
            return session.devices
        case .microphone:
            let session = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone],
                mediaType: .audio,
                position: .unspecified
            )
            return session.devices
        case .screen:
            return []
        }
    }
}

/// Errors thrown by the Capture camera & microphone adapter, clock conversion, and device setup layers.
public enum RecordCaptureAdapterError: LocalizedError, Equatable, Sendable {
    case permissionDenied(stream: RecordStreamKind, status: RecordCaptureAuthorizationStatus)
    case invalidConfiguration(String)
    case invalidTimestamp(String)
    case clockConversionFailed(stream: RecordStreamKind?, detail: String)
    case deviceNotFound(stream: RecordStreamKind, deviceID: String?)
    case deviceSetupFailed(stream: RecordStreamKind, detail: String)
    case sessionStartFailed(stream: RecordStreamKind, detail: String)
    case backendTimedOut(operation: String, stream: RecordStreamKind?)
    case invalidState(String)

    public var errorDescription: String? {
        switch self {
        case let .permissionDenied(stream, status):
            return "Capture permission denied for \(stream.rawValue) stream (status: \(status.rawValue))."
        case let .invalidConfiguration(detail):
            return "Invalid capture adapter configuration: \(detail)"
        case let .invalidTimestamp(detail):
            return "Invalid capture timestamp: \(detail)"
        case let .clockConversionFailed(stream, detail):
            if let stream {
                return "Clock conversion failed for \(stream.rawValue) stream: \(detail)"
            }
            return "Clock conversion failed: \(detail)"
        case let .deviceNotFound(stream, deviceID):
            if let deviceID {
                return "Capture device '\(deviceID)' was not found for \(stream.rawValue) stream."
            }
            return "No capture device is available for \(stream.rawValue) stream."
        case let .deviceSetupFailed(stream, detail):
            return "Failed to configure capture device for \(stream.rawValue) stream: \(detail)"
        case let .sessionStartFailed(stream, detail):
            return "Failed to start capture session for \(stream.rawValue) stream: \(detail)"
        case let .backendTimedOut(operation, stream):
            if let stream {
                return "Capture backend timed out during \(operation) for \(stream.rawValue) stream."
            }
            return "Capture backend timed out during \(operation)."
        case let .invalidState(detail):
            return "Invalid capture adapter state: \(detail)"
        }
    }
}
