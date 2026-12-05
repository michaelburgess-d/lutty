import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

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
        activeFrameRate: Double? = nil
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
            if kind == .camera {
                activeFormatInfo = Self.activeVideoFormat(for: device)
            } else {
                activeFormatInfo = (nil, nil, nil)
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
                activeFrameRate: activeFormatInfo.frameRate
            )
        }
    }

    private static func activeVideoFormat(
        for device: AVCaptureDevice
    ) -> (width: Int?, height: Int?, frameRate: Double?) {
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
