import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

// MARK: - Screen Target Descriptors & Options

/// Positive even pixel dimensions resolved for screen capture encoding.
public struct RecordScreenPixelSize: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// Serializable metadata describing a shareable display discovered via ScreenCaptureKit.
public struct RecordScreenDisplayDescriptor: Equatable, Hashable, Sendable {
    public let displayID: CGDirectDisplayID
    public let widthPoints: Int
    public let heightPoints: Int
    public let pointPixelScale: Double
    public let isMain: Bool
    public let name: String

    public init(
        displayID: CGDirectDisplayID,
        widthPoints: Int,
        heightPoints: Int,
        pointPixelScale: Double = 1.0,
        isMain: Bool = false,
        name: String? = nil
    ) {
        self.displayID = displayID
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.pointPixelScale = pointPixelScale
        self.isMain = isMain
        self.name = name ?? (isMain ? "Main Display (\(displayID))" : "Display \(displayID)")
    }

    public var nativePixelSize: RecordScreenPixelSize {
        let width = max(2, Int((Double(max(1, widthPoints)) * max(1.0, pointPixelScale) / 2.0).rounded()) * 2)
        let height = max(2, Int((Double(max(1, heightPoints)) * max(1.0, pointPixelScale) / 2.0).rounded()) * 2)
        return RecordScreenPixelSize(width: width, height: height)
    }

    public var deviceMetadata: RecordDeviceMetadata {
        RecordDeviceMetadata(
            deviceID: "display:\(displayID)",
            displayName: name,
            screenTargetKind: .display
        )
    }
}

/// Serializable metadata describing a shareable window discovered via ScreenCaptureKit.
public struct RecordScreenWindowDescriptor: Equatable, Hashable, Sendable {
    public let windowID: CGWindowID
    public let title: String?
    public let ownerName: String?
    public let ownerBundleIdentifier: String?
    public let ownerProcessID: pid_t?
    public let frame: CGRect
    public let isOnScreen: Bool
    public let isActive: Bool

    public init(
        windowID: CGWindowID,
        title: String? = nil,
        ownerName: String? = nil,
        ownerBundleIdentifier: String? = nil,
        ownerProcessID: pid_t? = nil,
        frame: CGRect = .zero,
        isOnScreen: Bool = true,
        isActive: Bool = true
    ) {
        self.windowID = windowID
        self.title = title
        self.ownerName = ownerName
        self.ownerBundleIdentifier = ownerBundleIdentifier
        self.ownerProcessID = ownerProcessID
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.isActive = isActive
    }

    public var displayName: String {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedOwner = ownerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedOwner.isEmpty && !trimmedTitle.isEmpty {
            return "\(trimmedOwner) — \(trimmedTitle)"
        }
        if !trimmedTitle.isEmpty {
            return trimmedTitle
        }
        if !trimmedOwner.isEmpty {
            return trimmedOwner
        }
        return "Window \(windowID)"
    }

    public var deviceMetadata: RecordDeviceMetadata {
        RecordDeviceMetadata(
            deviceID: "window:\(windowID)",
            displayName: displayName,
            screenTargetKind: .window
        )
    }
}

/// Serializable metadata describing a shareable running application discovered via ScreenCaptureKit.
public struct RecordScreenApplicationDescriptor: Equatable, Hashable, Sendable {
    public let bundleIdentifier: String
    public let name: String
    public let processID: pid_t

    public init(bundleIdentifier: String, name: String, processID: pid_t) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.processID = processID
    }

    public var deviceMetadata: RecordDeviceMetadata {
        let trimmedBundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = trimmedBundle.isEmpty ? "pid:\(processID)" : trimmedBundle
        let displayName = trimmedName.isEmpty ? identifier : trimmedName
        return RecordDeviceMetadata(
            deviceID: "application:\(identifier)",
            displayName: displayName,
            screenTargetKind: .application
        )
    }
}

/// Target selection for ScreenCaptureKit capture (display, single window, or single application).
public enum RecordScreenCaptureTarget: Equatable, Hashable, Sendable {
    case display(displayID: CGDirectDisplayID, excludeCurrentProcess: Bool = true)
    case window(windowID: CGWindowID)
    case application(bundleIdentifier: String?, processID: pid_t? = nil, displayID: CGDirectDisplayID? = nil)

    public var screenTargetKind: RecordDeviceMetadata.ScreenTargetKind {
        switch self {
        case .display:
            return .display
        case .window:
            return .window
        case .application:
            return .application
        }
    }

    public var fallbackDeviceMetadata: RecordDeviceMetadata {
        switch self {
        case let .display(displayID, _):
            return RecordDeviceMetadata(
                deviceID: "display:\(displayID)",
                displayName: "Display \(displayID)",
                screenTargetKind: .display
            )
        case let .window(windowID):
            return RecordDeviceMetadata(
                deviceID: "window:\(windowID)",
                displayName: "Window \(windowID)",
                screenTargetKind: .window
            )
        case let .application(bundleIdentifier, processID, _):
            let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let idPart: String
            if !trimmedBundle.isEmpty {
                idPart = trimmedBundle
            } else if let processID {
                idPart = "pid:\(processID)"
            } else {
                idPart = "unknown"
            }
            return RecordDeviceMetadata(
                deviceID: "application:\(idPart)",
                displayName: trimmedBundle.isEmpty ? idPart : trimmedBundle,
                screenTargetKind: .application
            )
        }
    }
}

/// Snapshot of shareable displays, windows, and applications returned by screen target discovery.
public struct RecordScreenShareableTargets: Equatable, Sendable {
    public let displays: [RecordScreenDisplayDescriptor]
    public let windows: [RecordScreenWindowDescriptor]
    public let applications: [RecordScreenApplicationDescriptor]

    public init(
        displays: [RecordScreenDisplayDescriptor] = [],
        windows: [RecordScreenWindowDescriptor] = [],
        applications: [RecordScreenApplicationDescriptor] = []
    ) {
        self.displays = displays
        self.windows = windows
        self.applications = applications
    }

    public func display(withID displayID: CGDirectDisplayID) -> RecordScreenDisplayDescriptor? {
        displays.first { $0.displayID == displayID }
    }

    public func window(withID windowID: CGWindowID) -> RecordScreenWindowDescriptor? {
        windows.first { $0.windowID == windowID }
    }

    public func application(
        bundleIdentifier: String? = nil,
        processID: pid_t? = nil
    ) -> RecordScreenApplicationDescriptor? {
        if let processID, let byPID = applications.first(where: { $0.processID == processID }) {
            return byPID
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return applications.first { $0.bundleIdentifier == bundleIdentifier }
        }
        return nil
    }

    public func deviceMetadata(for target: RecordScreenCaptureTarget) -> RecordDeviceMetadata? {
        switch target {
        case let .display(displayID, _):
            return display(withID: displayID)?.deviceMetadata
        case let .window(windowID):
            return window(withID: windowID)?.deviceMetadata
        case let .application(bundleIdentifier, processID, _):
            return application(bundleIdentifier: bundleIdentifier, processID: processID)?.deviceMetadata
        }
    }
}

/// Configuration options for ScreenCaptureKit screen video and optional system audio capture.
public struct RecordScreenCaptureOptions: Equatable, Sendable {
    public let target: RecordScreenCaptureTarget
    public let maxLongEdgePixels: Int?
    public let frameRate: Double
    public let showsCursor: Bool
    public let capturesSystemAudio: Bool
    public let excludesCurrentProcessAudio: Bool
    public let audioSampleRate: Double
    public let audioChannels: Int
    public let colorSpace: RecordColorSpace
    public let queueDepth: Int
    public let operationTimeout: Duration

    public init(
        target: RecordScreenCaptureTarget,
        maxLongEdgePixels: Int? = 3840,
        frameRate: Double = 30,
        showsCursor: Bool = true,
        capturesSystemAudio: Bool = false,
        excludesCurrentProcessAudio: Bool = true,
        audioSampleRate: Double = 48_000,
        audioChannels: Int = 2,
        colorSpace: RecordColorSpace = .sRGB,
        queueDepth: Int = 6,
        operationTimeout: Duration = .seconds(15)
    ) {
        self.target = target
        self.maxLongEdgePixels = maxLongEdgePixels
        self.frameRate = frameRate
        self.showsCursor = showsCursor
        self.capturesSystemAudio = capturesSystemAudio
        self.excludesCurrentProcessAudio = excludesCurrentProcessAudio
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.colorSpace = colorSpace
        self.queueDepth = queueDepth
        self.operationTimeout = operationTimeout
    }
}

// MARK: - Even-Dimension 4K Cap Sizing Helper

/// Computes even-dimension pixel sizes for ScreenCaptureKit streams (`scalesToFit = true`, `preservesAspectRatio = true`).
public enum RecordScreenCaptureSizing {
    /// Resolves even positive pixel dimensions from logical point dimensions and scale factor,
    /// optionally capping the long edge at `maxLongEdgePixels` (default 3840 for 4K).
    public static func resolvedPixelSize(
        sourceWidthPoints: Double,
        sourceHeightPoints: Double,
        pointPixelScale: Double = 1.0,
        maxLongEdgePixels: Int? = 3840
    ) throws -> RecordScreenPixelSize {
        guard sourceWidthPoints.isFinite, sourceWidthPoints > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Screen source width in points must be finite and positive."
            )
        }
        guard sourceHeightPoints.isFinite, sourceHeightPoints > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Screen source height in points must be finite and positive."
            )
        }
        guard pointPixelScale.isFinite, pointPixelScale > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Screen pointPixelScale must be finite and positive."
            )
        }

        let maxEvenEdge: Int?
        if let maxLongEdgePixels {
            guard maxLongEdgePixels >= 2 else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Screen maxLongEdgePixels must be at least 2 when specified."
                )
            }
            maxEvenEdge = maxLongEdgePixels - (maxLongEdgePixels % 2)
        } else {
            maxEvenEdge = nil
        }

        let rawWidth = sourceWidthPoints * pointPixelScale
        let rawHeight = sourceHeightPoints * pointPixelScale
        guard rawWidth.isFinite, rawHeight.isFinite, rawWidth > 0, rawHeight > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Resolved screen pixel dimensions overflowed finite bounds."
            )
        }

        let scale: Double
        if let cap = maxEvenEdge {
            let longEdge = max(rawWidth, rawHeight)
            let capDouble = Double(cap)
            scale = longEdge > capDouble ? (capDouble / longEdge) : 1.0
        } else {
            scale = 1.0
        }

        let scaledWidth = rawWidth * scale
        let scaledHeight = rawHeight * scale
        guard scaledWidth <= Double(Int.max / 2), scaledHeight <= Double(Int.max / 2) else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Resolved screen pixel dimensions exceed supported integer bounds."
            )
        }

        func roundEven(_ value: Double) -> Int {
            let rounded = Int((value / 2.0).rounded()) * 2
            var clamped = max(2, rounded)
            if let cap = maxEvenEdge {
                clamped = min(cap, clamped)
            }
            return clamped
        }

        return RecordScreenPixelSize(
            width: roundEven(scaledWidth),
            height: roundEven(scaledHeight)
        )
    }

    /// Resolves the native (uncapped) even pixel dimensions for a discovered window using the backing scale
    /// of the display whose CoreGraphics bounds intersect `window.frame` (falling back to the main display's
    /// scale, the first display's scale, or `defaultScale`).
    public static func nativePixelSize(
        for window: RecordScreenWindowDescriptor,
        displays: [RecordScreenDisplayDescriptor],
        defaultScale: Double = 2.0
    ) -> RecordScreenPixelSize? {
        guard window.frame.width > 0, window.frame.height > 0 else { return nil }
        let matchingDisplay = displays.first { display in
            CGDisplayBounds(display.displayID).intersects(window.frame)
        } ?? displays.first(where: \.isMain) ?? displays.first
        let scale = matchingDisplay?.pointPixelScale ?? defaultScale
        return try? resolvedPixelSize(
            sourceWidthPoints: Double(window.frame.width),
            sourceHeightPoints: Double(window.frame.height),
            pointPixelScale: scale,
            maxLongEdgePixels: nil
        )
    }
}

// MARK: - Screen Target Discovery Seam

/// Discovery seam for enumerating shareable displays, windows, and applications.
public protocol RecordScreenTargetDiscovering: Sendable {
    func discoverTargets(
        excludingDesktopWindows: Bool,
        onScreenWindowsOnly: Bool
    ) async throws -> RecordScreenShareableTargets
}

public extension RecordScreenTargetDiscovering {
    func discoverTargets(
        excludingDesktopWindows: Bool = true,
        onScreenWindowsOnly: Bool = true
    ) async throws -> RecordScreenShareableTargets {
        try await discoverTargets(
            excludingDesktopWindows: excludingDesktopWindows,
            onScreenWindowsOnly: onScreenWindowsOnly
        )
    }
}

/// Permission-gated, timeout-bounded live ScreenCaptureKit target discovery (macOS 14.0 compatible).
public struct SystemRecordScreenTargetDiscovery: RecordScreenTargetDiscovering {
    private let authorizer: any RecordCapturePermissionAuthorizer
    private let operationTimeout: Duration

    public init(
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        operationTimeout: Duration = .seconds(15)
    ) {
        self.authorizer = authorizer
        self.operationTimeout = operationTimeout
    }

    public func discoverTargets(
        excludingDesktopWindows: Bool = true,
        onScreenWindowsOnly: Bool = true
    ) async throws -> RecordScreenShareableTargets {
        let status = authorizer.authorizationStatus(for: .screen)
        guard status == .authorized else {
            throw RecordCaptureAdapterError.permissionDenied(stream: .screen, status: status)
        }
        guard operationTimeout > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen discovery timeout must be positive.")
        }

        return try await RecordAVCaptureController.runBoundedOperation(
            operationTimeout,
            operationName: "discoverScreenTargets",
            stream: .screen
        ) {
            let content = try await RecordScreenCaptureHelpers.fetchShareableContent(
                excludingDesktopWindows: excludingDesktopWindows,
                onScreenWindowsOnly: onScreenWindowsOnly
            )
            return RecordScreenCaptureHelpers.buildShareableTargets(from: content.value)
        }
    }
}

// MARK: - Screen Backend Factory & Live ScreenCaptureKit Backend

/// Factory creating ScreenCaptureKit stream backends.
public protocol RecordScreenCaptureBackendFactory: Sendable {
    func makeScreenBackend(
        options: RecordScreenCaptureOptions,
        config: RecordCaptureVideoConfig
    ) throws -> any RecordCaptureStreamBackend
}

/// Live ScreenCaptureKit backend factory producing isolated `SCStream` backends (macOS 14.0 compatible).
public struct SystemRecordScreenCaptureBackendFactory: RecordScreenCaptureBackendFactory {
    private let authorizer: any RecordCapturePermissionAuthorizer
    private let hostClock: any RecordCaptureHostClock

    public init(
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock()
    ) {
        self.authorizer = authorizer
        self.hostClock = hostClock
    }

    public func makeScreenBackend(
        options: RecordScreenCaptureOptions,
        config: RecordCaptureVideoConfig
    ) throws -> any RecordCaptureStreamBackend {
        ScreenCaptureKitStreamBackend(
            options: options,
            config: config,
            authorizer: authorizer,
            hostClock: hostClock
        )
    }
}

/// Live ScreenCaptureKit stream backend using strictly macOS 14.0-available `SCStream` APIs.
internal final class ScreenCaptureKitStreamBackend: RecordCaptureStreamBackend, @unchecked Sendable {
    let streamKind: RecordStreamKind = .screen

    private let options: RecordScreenCaptureOptions
    private let config: RecordCaptureVideoConfig
    private let authorizer: any RecordCapturePermissionAuthorizer
    private let hostClock: any RecordCaptureHostClock
    private let videoOutputQueue = DispatchQueue(label: "lutty.record.sck.video.output", qos: .userInitiated)
    private let audioOutputQueue = DispatchQueue(label: "lutty.record.sck.audio.output", qos: .userInitiated)
    private let stateLock = NSLock()

    private var _resolvedDeviceMetadata: RecordDeviceMetadata?
    private var stream: SCStream?
    private var delegateBridge: ScreenStreamDelegateBridge?
    private var starting = false
    private var started = false
    private var stopped = false
    private var faultEmitted = false

    init(
        options: RecordScreenCaptureOptions,
        config: RecordCaptureVideoConfig,
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock()
    ) {
        self.options = options
        self.config = config
        self.authorizer = authorizer
        self.hostClock = hostClock
    }

    deinit {
        let (scStream, bridge, wasStarted, capturesAudio) = stateLock.withLock {
            () -> (SCStream?, ScreenStreamDelegateBridge?, Bool, Bool) in
            stopped = true
            starting = false
            let currentStream = stream
            let currentBridge = delegateBridge
            let wasRunning = started
            stream = nil
            delegateBridge = nil
            started = false
            return (currentStream, currentBridge, wasRunning, options.capturesSystemAudio)
        }
        bridge?.deactivate()
        guard let scStream else { return }
        if wasStarted {
            let streamBox = UncheckedBox(scStream)
            let bridgeBox = bridge.map { UncheckedBox($0) }
            scStream.stopCapture { _ in
                if let bridgeBox {
                    try? streamBox.value.removeStreamOutput(bridgeBox.value, type: .screen)
                    if capturesAudio {
                        try? streamBox.value.removeStreamOutput(bridgeBox.value, type: .audio)
                    }
                }
            }
        } else if let bridge {
            try? scStream.removeStreamOutput(bridge, type: .screen)
            if capturesAudio {
                try? scStream.removeStreamOutput(bridge, type: .audio)
            }
        }
    }

    var resolvedDeviceMetadata: RecordDeviceMetadata? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _resolvedDeviceMetadata
    }

    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
        // Defense-in-depth permission check before touching SCShareableContent.
        let status = authorizer.authorizationStatus(for: .screen)
        guard status == .authorized else {
            throw RecordCaptureAdapterError.permissionDenied(stream: .screen, status: status)
        }
        try RecordScreenCaptureHelpers.validateOptions(options, videoConfig: config)

        let timeout = options.operationTimeout
        let target = options.target
        let contentBox = try await RecordAVCaptureController.runBoundedOperation(
            timeout,
            operationName: "fetchShareableContent",
            stream: .screen
        ) {
            try await RecordScreenCaptureHelpers.fetchShareableContent(
                excludingDesktopWindows: true,
                onScreenWindowsOnly: false
            )
        }

        let (filter, metadata) = try RecordScreenCaptureHelpers.resolveContentFilter(
            for: target,
            in: contentBox.value
        )

        let scConfig = RecordScreenCaptureHelpers.makeStreamConfiguration(
            options: options,
            videoConfig: config
        )

        let bridge = ScreenStreamDelegateBridge(
            onEvent: onEvent,
            onStopWithError: { [weak self] error in
                self?.handleStreamDidStop(error: error, onEvent: onEvent)
            }
        )

        let scStream = SCStream(filter: filter, configuration: scConfig, delegate: bridge)
        do {
            try scStream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: videoOutputQueue)
            if options.capturesSystemAudio {
                try scStream.addStreamOutput(bridge, type: .audio, sampleHandlerQueue: audioOutputQueue)
            }
        } catch {
            bridge.deactivate()
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: error.localizedDescription
            )
        }

        let wasStoppedBeforeCommit = stateLock.withLock { () -> Bool in
            if stopped {
                return true
            }
            _resolvedDeviceMetadata = metadata
            stream = scStream
            delegateBridge = bridge
            starting = false
            started = false
            faultEmitted = false
            return false
        }
        if wasStoppedBeforeCommit {
            bridge.deactivate()
            try? scStream.removeStreamOutput(bridge, type: .screen)
            if options.capturesSystemAudio {
                try? scStream.removeStreamOutput(bridge, type: .audio)
            }
            throw RecordCaptureAdapterError.invalidState("Screen capture backend was stopped before prepare completed.")
        }
    }

    func start() async throws {
        let (scStream, bridge) = try stateLock.withLock { () -> (SCStream, ScreenStreamDelegateBridge) in
            guard let scStream = stream, let bridge = delegateBridge,
                  !starting, !started, !stopped, !faultEmitted else {
                throw RecordCaptureAdapterError.invalidState("Screen capture backend is not prepared.")
            }
            starting = true
            return (scStream, bridge)
        }

        bridge.setActive(true)
        let streamBox = UncheckedBox(scStream)
        let bridgeBox = UncheckedBox(bridge)
        let capturesAudio = options.capturesSystemAudio
        do {
            try await RecordAVCaptureController.runBoundedOperation(
                options.operationTimeout,
                operationName: "startScreenCapture",
                stream: .screen
            ) { [weak self] in
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    streamBox.value.startCapture { [weak self] error in
                        if let error {
                            self?.stateLock.withLock {
                                self?.starting = false
                            }
                            continuation.resume(throwing: error)
                            return
                        }
                        let shouldAbort = self?.stateLock.withLock { () -> Bool in
                            guard let self else { return true }
                            self.starting = false
                            if self.stopped || self.faultEmitted {
                                return true
                            }
                            self.started = true
                            return false
                        } ?? true

                        if shouldAbort {
                            bridgeBox.value.deactivate()
                            streamBox.value.stopCapture { _ in
                                try? streamBox.value.removeStreamOutput(bridgeBox.value, type: .screen)
                                if capturesAudio {
                                    try? streamBox.value.removeStreamOutput(bridgeBox.value, type: .audio)
                                }
                                continuation.resume(
                                    throwing: RecordCaptureAdapterError.invalidState(
                                        "Screen capture backend was stopped while starting."
                                    )
                                )
                            }
                        } else {
                            continuation.resume()
                        }
                    }
                }
            }
        } catch {
            let (failedStream, failedBridge, wasStarted) = stateLock.withLock {
                () -> (SCStream?, ScreenStreamDelegateBridge?, Bool) in
                stopped = true
                starting = false
                let currentStream = stream
                let currentBridge = delegateBridge
                let wasRunning = started
                stream = nil
                delegateBridge = nil
                started = false
                return (currentStream, currentBridge, wasRunning)
            }
            (failedBridge ?? bridge).deactivate()
            if wasStarted, let failedStream {
                let cleanupStream = UncheckedBox(failedStream)
                _ = await RecordAVCaptureController.runBoundedCleanup(
                    options.operationTimeout,
                    operationName: "stopScreenCaptureAfterFailure",
                    stream: .screen
                ) {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        cleanupStream.value.stopCapture { _ in
                            continuation.resume()
                        }
                    }
                }
            }
            if let failedStream {
                let outputBridge = failedBridge ?? bridge
                try? failedStream.removeStreamOutput(outputBridge, type: .screen)
                if capturesAudio {
                    try? failedStream.removeStreamOutput(outputBridge, type: .audio)
                }
            }
            if error is CancellationError {
                throw CancellationError()
            }
            if let adapterError = error as? RecordCaptureAdapterError {
                throw adapterError
            }
            throw RecordCaptureAdapterError.sessionStartFailed(
                stream: .screen,
                detail: error.localizedDescription
            )
        }

        if stateLock.withLock({ stopped || faultEmitted }) {
            bridge.deactivate()
            throw RecordCaptureAdapterError.invalidState("Screen capture backend was stopped while starting.")
        }
    }

    func stop() async {
        let (scStream, bridge, wasStarted, capturesAudio) = stateLock.withLock {
            () -> (SCStream?, ScreenStreamDelegateBridge?, Bool, Bool) in
            stopped = true
            starting = false
            let currentStream = stream
            let currentBridge = delegateBridge
            let wasRunning = started
            stream = nil
            delegateBridge = nil
            started = false
            return (currentStream, currentBridge, wasRunning, options.capturesSystemAudio)
        }

        bridge?.deactivate()
        guard let scStream else { return }

        if wasStarted {
            let streamBox = UncheckedBox(scStream)
            _ = await RecordAVCaptureController.runBoundedCleanup(
                options.operationTimeout,
                operationName: "stopScreenCapture",
                stream: .screen
            ) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    streamBox.value.stopCapture { _ in
                        continuation.resume()
                    }
                }
            }
        }

        if let bridge {
            try? scStream.removeStreamOutput(bridge, type: .screen)
            if capturesAudio {
                try? scStream.removeStreamOutput(bridge, type: .audio)
            }
        }
    }

    private func handleStreamDidStop(
        error: Error,
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void
    ) {
        let (shouldEmit, bridge) = stateLock.withLock { () -> (Bool, ScreenStreamDelegateBridge?) in
            guard !faultEmitted && !stopped else {
                return (false, nil)
            }
            faultEmitted = true
            started = false
            return (true, delegateBridge)
        }
        guard shouldEmit else { return }
        bridge?.deactivate()
        let (reason, detail) = RecordScreenCaptureHelpers.mapStreamError(error)
        onEvent(.fault(reason: reason, hostTime: hostClock.now(), detail: detail))
    }
}

// MARK: - SCStream Delegate Bridge

private final class ScreenStreamDelegateBridge: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var onEvent: (@Sendable (RecordCaptureStreamEvent) -> Void)?
    private var onStopWithError: (@Sendable (Error) -> Void)?
    private var active = false
    private var lastVideoHostNS: Int64?
    private var lastAudioHostNS: Int64?

    init(
        onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void,
        onStopWithError: @escaping @Sendable (Error) -> Void
    ) {
        self.onEvent = onEvent
        self.onStopWithError = onStopWithError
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
        onStopWithError = nil
        lock.unlock()
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        let (isActive, callback, prevVideoNS, prevAudioNS) = lock.withLock {
            (active, onEvent, lastVideoHostNS, lastAudioHostNS)
        }
        guard isActive, let callback else { return }

        switch type {
        case .screen:
            guard let extracted = RecordScreenCaptureHelpers.extractScreenFrame(
                from: sampleBuffer,
                synchronizationClock: stream.synchronizationClock,
                lastAcceptedHostNanoseconds: prevVideoNS
            ) else {
                return
            }
            let accepted = lock.withLock { () -> Bool in
                guard active else { return false }
                if let currentLast = lastVideoHostNS, extracted.hostNanoseconds <= currentLast {
                    return false
                }
                lastVideoHostNS = extracted.hostNanoseconds
                return true
            }
            guard accepted else { return }
            callback(.videoFrame(
                pixelBuffer: extracted.pixelBuffer,
                presentationTime: extracted.rawPresentationTime,
                duration: nil,
                clockMapper: extracted.clockMapper
            ))

        case .audio:
            guard let extracted = RecordScreenCaptureHelpers.extractScreenAudio(
                from: sampleBuffer,
                synchronizationClock: stream.synchronizationClock,
                lastAcceptedHostNanoseconds: prevAudioNS
            ) else {
                return
            }
            let accepted = lock.withLock { () -> Bool in
                guard active else { return false }
                if let currentLast = lastAudioHostNS, extracted.hostNanoseconds <= currentLast {
                    return false
                }
                lastAudioHostNS = extracted.hostNanoseconds
                return true
            }
            guard accepted else { return }
            callback(.audioBuffer(
                buffer: extracted.buffer,
                presentationTime: extracted.rawPresentationTime,
                clockMapper: extracted.clockMapper
            ))

        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let handler = lock.withLock { onStopWithError }
        handler?(error)
    }
}

// MARK: - Testable Sample Extraction, Config, & Error Mapping Helpers

internal enum RecordScreenCaptureHelpers {
    /// Carries an already-converted host timestamp alongside the source-clock `rawPTS` so downstream
    /// drift tracking observes the exact `(rawPTS, hostTime)` anchor pair without re-sampling `CMClock`.
    internal struct PreconvertedClockMapper: RecordCaptureClockMapping, Equatable, Sendable {
        let hostTime: CMTime

        init(hostTime: CMTime) {
            self.hostTime = hostTime
        }

        func convertToHostTime(_ sourceTime: CMTime) throws -> CMTime {
            guard TimelineTimeMath.isTimelineTime(hostTime), hostTime.value >= 0 else {
                throw RecordCaptureAdapterError.invalidTimestamp(
                    "Preconverted host timestamp must be a non-negative finite timeline CMTime."
                )
            }
            _ = try RecordClock.normalizeHostTimestamp(hostTime)
            return hostTime
        }
    }

    internal struct ExtractedScreenFrame: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
        let rawPresentationTime: CMTime
        let hostTime: CMTime
        let hostNanoseconds: Int64

        var clockMapper: PreconvertedClockMapper {
            PreconvertedClockMapper(hostTime: hostTime)
        }
    }

    internal struct ExtractedScreenAudio: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
        let rawPresentationTime: CMTime
        let hostTime: CMTime
        let hostNanoseconds: Int64

        var clockMapper: PreconvertedClockMapper {
            PreconvertedClockMapper(hostTime: hostTime)
        }
    }

    /// Validates `SCStreamFrameInfo.status`, extracts the pixel buffer, converts its presentation time
    /// onto the monotonic host clock (with `SCStreamFrameInfo.displayTime` Mach-tick fallback), and
    /// drops non-advancing timestamps.
    internal static func extractScreenFrame(
        from sampleBuffer: CMSampleBuffer,
        synchronizationClock: CMClock?,
        clockMapper: (any RecordCaptureClockMapping)? = nil,
        lastAcceptedHostNanoseconds: Int64? = nil
    ) -> ExtractedScreenFrame? {
        guard let attachments = sampleAttachments(from: sampleBuffer),
              let status = frameStatus(from: attachments),
              status == .complete || status == .started else {
            return nil
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return nil
        }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let effectiveRawPTS: CMTime
        let hostTime: CMTime

        if let converted = convertTimestamp(
            rawPTS,
            synchronizationClock: synchronizationClock,
            clockMapper: clockMapper
        ) {
            effectiveRawPTS = rawPTS
            hostTime = converted
        } else if let displayTicks = displayTimeTicks(from: attachments) {
            let fallbackHost = CMClockMakeHostTimeFromSystemUnits(displayTicks)
            guard TimelineTimeMath.isTimelineTime(fallbackHost), fallbackHost.value >= 0 else {
                return nil
            }
            effectiveRawPTS = fallbackHost
            hostTime = fallbackHost
        } else {
            return nil
        }

        guard let hostNS = try? RecordClock.normalizeHostTimestamp(hostTime) else {
            return nil
        }
        if let lastAcceptedHostNanoseconds, hostNS <= lastAcceptedHostNanoseconds {
            return nil
        }

        return ExtractedScreenFrame(
            pixelBuffer: pixelBuffer,
            rawPresentationTime: effectiveRawPTS,
            hostTime: hostTime,
            hostNanoseconds: hostNS
        )
    }

    /// Synchronously copies a `SCStreamOutputType.audio` `CMSampleBuffer` into an owned `AVAudioPCMBuffer`
    /// (zero `CMSampleBuffer` retention), converts its timestamp onto the host clock, and drops non-advancing timestamps.
    internal static func extractScreenAudio(
        from sampleBuffer: CMSampleBuffer,
        synchronizationClock: CMClock?,
        clockMapper: (any RecordCaptureClockMapping)? = nil,
        lastAcceptedHostNanoseconds: Int64? = nil
    ) -> ExtractedScreenAudio? {
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard let hostTime = convertTimestamp(
            rawPTS,
            synchronizationClock: synchronizationClock,
            clockMapper: clockMapper
        ) else {
            return nil
        }
        guard let hostNS = try? RecordClock.normalizeHostTimestamp(hostTime) else {
            return nil
        }
        if let lastAcceptedHostNanoseconds, hostNS <= lastAcceptedHostNanoseconds {
            return nil
        }
        guard let pcmBuffer = try? copyAudioPCMBuffer(from: sampleBuffer) else {
            return nil
        }
        return ExtractedScreenAudio(
            buffer: pcmBuffer,
            rawPresentationTime: rawPTS,
            hostTime: hostTime,
            hostNanoseconds: hostNS
        )
    }

    /// Synchronously copies linear PCM audio (`Float32`, `Int16`, or `Int32`, interleaved or planar) from a
    /// `CMSampleBuffer` into an owned `AVAudioPCMBuffer` so the `CMSampleBuffer` is never retained past callback return.
    internal static func copyAudioPCMBuffer(from sampleBuffer: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: "Screen audio sample buffer is missing an audio format description."
            )
        }
        var asbd = asbdPointer.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: "Screen audio sample buffer is not linear PCM (formatID: \(asbd.mFormatID))."
            )
        }
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: "Could not construct AVAudioFormat from screen audio sample buffer."
            )
        }
        switch format.commonFormat {
        case .pcmFormatFloat32, .pcmFormatInt16, .pcmFormatInt32:
            break
        default:
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: "Unsupported screen audio PCM common format (\(format.commonFormat.rawValue))."
            )
        }

        let sampleCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard sampleCount > 0, let frameCount = AVAudioFrameCount(exactly: sampleCount) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: "Screen audio sample buffer contains zero frames."
            )
        }
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw RecordCaptureAdapterError.deviceSetupFailed(
                stream: .screen,
                detail: "Could not allocate AVAudioPCMBuffer for \(frameCount) screen audio frames."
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
                stream: .screen,
                detail: "Failed to query screen audio buffer list size (OSStatus \(sizeStatus))."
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
                stream: .screen,
                detail: "Failed to extract screen audio buffer list (OSStatus \(copyStatus))."
            )
        }

        try withExtendedLifetime(blockBuffer) {
            let sourceList = UnsafeMutableAudioBufferListPointer(audioBufferListPointer)
            let destinationList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
            guard sourceList.count == destinationList.count else {
                throw RecordCaptureAdapterError.deviceSetupFailed(
                    stream: .screen,
                    detail: "Screen audio buffer list plane mismatch (\(sourceList.count) vs \(destinationList.count))."
                )
            }

            for index in 0..<sourceList.count {
                let src = sourceList[index]
                let dst = destinationList[index]
                guard let srcData = src.mData,
                      let dstData = dst.mData,
                      dst.mDataByteSize > 0,
                      src.mDataByteSize >= dst.mDataByteSize else {
                    throw RecordCaptureAdapterError.deviceSetupFailed(
                        stream: .screen,
                        detail: "Screen audio plane \(index) has invalid byte size (\(src.mDataByteSize) vs \(dst.mDataByteSize))."
                    )
                }
                memcpy(dstData, srcData, Int(dst.mDataByteSize))
            }
        }
        return pcmBuffer
    }

    /// Maps ScreenCaptureKit stream errors to structured `RecordInterruptionReason` values using raw
    /// `SCStreamErrorDomain` codes for macOS 14.0 compatibility across newer SDK error codes.
    internal static func mapStreamError(_ error: Error) -> (RecordInterruptionReason, String) {
        let nsError = error as NSError
        let detail = nsError.localizedDescription.isEmpty
            ? "ScreenCaptureKit stream stopped with error code \(nsError.code)."
            : nsError.localizedDescription

        guard nsError.domain == SCStreamErrorDomain else {
            return (.captureError, detail)
        }

        switch nsError.code {
        case -3801, // SCStreamErrorUserDeclined
             -3803: // SCStreamErrorMissingEntitlements
            return (.permissionRevoked, detail)
        case -3817: // SCStreamErrorUserStopped
            return (.userCancelled, detail)
        case -3804, // SCStreamErrorFailedApplicationConnectionInvalid
             -3805, // SCStreamErrorFailedApplicationConnectionInterrupted
             -3806, // SCStreamErrorFailedNoMatchingApplicationContext
             -3813, // SCStreamErrorNoWindowList
             -3814, // SCStreamErrorNoDisplayList
             -3815: // SCStreamErrorNoCaptureSource
            return (.targetClosed, detail)
        case -3822: // SCStreamErrorInsufficientStorage
            return (.diskSpaceLow, detail)
        case -3802, // SCStreamErrorFailedToStart
             -3807, // SCStreamErrorAttemptToStartStreamState
             -3808, // SCStreamErrorAttemptToStopStreamState
             -3809, // SCStreamErrorAttemptToUpdateFilterState
             -3810, // SCStreamErrorAttemptToConfigState
             -3811, // SCStreamErrorInternalError
             -3812, // SCStreamErrorInvalidParameter
             -3816, // SCStreamErrorRemovingStream
             -3818, // SCStreamErrorFailedToStartAudioCapture
             -3819, // SCStreamErrorFailedToStopAudioCapture
             -3820, // SCStreamErrorFailedToStartMicrophoneCapture
             -3821, // SCStreamErrorSystemStoppedStream
             -3823: // SCStreamErrorNotSupported
            return (.captureError, detail)
        default:
            return (.captureError, detail)
        }
    }

    internal static func validateOptions(
        _ options: RecordScreenCaptureOptions,
        videoConfig: RecordCaptureVideoConfig
    ) throws {
        guard videoConfig.width > 0, videoConfig.height > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen video dimensions must be positive.")
        }
        guard options.frameRate.isFinite, options.frameRate > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen frameRate must be finite and positive.")
        }
        guard (1...8).contains(options.queueDepth) else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen queueDepth must be between 1 and 8.")
        }
        if let maxEdge = options.maxLongEdgePixels {
            guard maxEdge >= 2 else {
                throw RecordCaptureAdapterError.invalidConfiguration("Screen maxLongEdgePixels must be at least 2.")
            }
        }
        if options.capturesSystemAudio {
            guard options.audioSampleRate.isFinite, options.audioSampleRate > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration("Screen audioSampleRate must be finite and positive.")
            }
            guard options.audioChannels > 0 else {
                throw RecordCaptureAdapterError.invalidConfiguration("Screen audioChannels must be positive.")
            }
        }
        guard options.operationTimeout > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen operationTimeout must be positive.")
        }
        if case let .application(bundleIdentifier, processID, _) = options.target {
            let trimmed = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty || processID != nil else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Application screen capture target requires a non-empty bundleIdentifier or processID."
                )
            }
        }
    }

    internal static func fetchShareableContent(
        excludingDesktopWindows: Bool,
        onScreenWindowsOnly: Bool
    ) async throws -> UncheckedBox<SCShareableContent> {
        try await withCheckedThrowingContinuation { continuation in
            SCShareableContent.getExcludingDesktopWindows(
                excludingDesktopWindows,
                onScreenWindowsOnly: onScreenWindowsOnly
            ) { content, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let content {
                    continuation.resume(returning: UncheckedBox(content))
                } else {
                    continuation.resume(throwing: RecordCaptureAdapterError.deviceSetupFailed(
                        stream: .screen,
                        detail: "SCShareableContent returned neither content nor error."
                    ))
                }
            }
        }
    }

    internal static func buildShareableTargets(from content: SCShareableContent) -> RecordScreenShareableTargets {
        let mainDisplayID = CGMainDisplayID()
        let displays = content.displays.map { display -> RecordScreenDisplayDescriptor in
            let scale = displayPointPixelScale(for: display)
            return RecordScreenDisplayDescriptor(
                displayID: display.displayID,
                widthPoints: display.width,
                heightPoints: display.height,
                pointPixelScale: scale,
                isMain: display.displayID == mainDisplayID
            )
        }
        let windows = content.windows.map { window -> RecordScreenWindowDescriptor in
            RecordScreenWindowDescriptor(
                windowID: window.windowID,
                title: window.title,
                ownerName: window.owningApplication?.applicationName,
                ownerBundleIdentifier: window.owningApplication?.bundleIdentifier,
                ownerProcessID: window.owningApplication?.processID,
                frame: window.frame,
                isOnScreen: window.isOnScreen,
                isActive: window.isActive
            )
        }
        let applications = content.applications.map { app -> RecordScreenApplicationDescriptor in
            RecordScreenApplicationDescriptor(
                bundleIdentifier: app.bundleIdentifier,
                name: app.applicationName,
                processID: app.processID
            )
        }
        return RecordScreenShareableTargets(
            displays: displays,
            windows: windows,
            applications: applications
        )
    }

    internal static func resolveContentFilter(
        for target: RecordScreenCaptureTarget,
        in content: SCShareableContent
    ) throws -> (SCContentFilter, RecordDeviceMetadata) {
        switch target {
        case let .display(displayID, excludeCurrentProcess):
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw RecordCaptureAdapterError.deviceNotFound(
                    stream: .screen,
                    deviceID: "display:\(displayID)"
                )
            }
            let filter: SCContentFilter
            if excludeCurrentProcess {
                let currentPID = ProcessInfo.processInfo.processIdentifier
                let excludedApps = content.applications.filter { $0.processID == currentPID }
                filter = SCContentFilter(
                    display: display,
                    excludingApplications: excludedApps,
                    exceptingWindows: []
                )
            } else {
                filter = SCContentFilter(display: display, excludingWindows: [])
            }
            let mainID = CGMainDisplayID()
            let metadata = RecordDeviceMetadata(
                deviceID: "display:\(display.displayID)",
                displayName: display.displayID == mainID
                    ? "Main Display (\(display.displayID))"
                    : "Display \(display.displayID)",
                screenTargetKind: .display
            )
            return (filter, metadata)

        case let .window(windowID):
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                throw RecordCaptureAdapterError.deviceNotFound(
                    stream: .screen,
                    deviceID: "window:\(windowID)"
                )
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let descriptor = RecordScreenWindowDescriptor(
                windowID: window.windowID,
                title: window.title,
                ownerName: window.owningApplication?.applicationName,
                ownerBundleIdentifier: window.owningApplication?.bundleIdentifier,
                ownerProcessID: window.owningApplication?.processID,
                frame: window.frame,
                isOnScreen: window.isOnScreen,
                isActive: window.isActive
            )
            return (filter, descriptor.deviceMetadata)

        case let .application(bundleIdentifier, processID, displayID):
            let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let matchingApps = content.applications.filter { app in
                if let processID {
                    return app.processID == processID
                }
                return !trimmedBundle.isEmpty && app.bundleIdentifier == trimmedBundle
            }
            guard let primaryApp = matchingApps.first else {
                throw RecordCaptureAdapterError.deviceNotFound(
                    stream: .screen,
                    deviceID: target.fallbackDeviceMetadata.deviceID
                )
            }
            let targetDisplay: SCDisplay?
            if let displayID {
                targetDisplay = content.displays.first { $0.displayID == displayID }
            } else {
                let mainID = CGMainDisplayID()
                targetDisplay = content.displays.first { $0.displayID == mainID } ?? content.displays.first
            }
            guard let display = targetDisplay else {
                throw RecordCaptureAdapterError.deviceNotFound(
                    stream: .screen,
                    deviceID: displayID.map { "display:\($0)" }
                )
            }
            let filter = SCContentFilter(
                display: display,
                including: matchingApps,
                exceptingWindows: []
            )
            let descriptor = RecordScreenApplicationDescriptor(
                bundleIdentifier: primaryApp.bundleIdentifier,
                name: primaryApp.applicationName,
                processID: primaryApp.processID
            )
            return (filter, descriptor.deviceMetadata)
        }
    }

    internal static func makeStreamConfiguration(
        options: RecordScreenCaptureOptions,
        videoConfig: RecordCaptureVideoConfig
    ) -> SCStreamConfiguration {
        let scConfig = SCStreamConfiguration()
        scConfig.width = videoConfig.width
        scConfig.height = videoConfig.height
        scConfig.scalesToFit = true
        scConfig.preservesAspectRatio = true
        scConfig.pixelFormat = kCVPixelFormatType_32BGRA
        scConfig.showsCursor = options.showsCursor
        scConfig.queueDepth = options.queueDepth
        let ticks = max(1, Int64((120_000.0 / options.frameRate).rounded()))
        scConfig.minimumFrameInterval = CMTime(value: ticks, timescale: 120_000)
        if options.colorSpace == .sRGB {
            scConfig.colorSpaceName = CGColorSpace.sRGB
        }
        scConfig.capturesAudio = options.capturesSystemAudio
        if options.capturesSystemAudio {
            scConfig.excludesCurrentProcessAudio = options.excludesCurrentProcessAudio
            scConfig.sampleRate = Int(options.audioSampleRate.rounded())
            scConfig.channelCount = options.audioChannels
        }
        return scConfig
    }

    // MARK: - Private Attachment & Clock Helpers

    private static func convertTimestamp(
        _ rawPTS: CMTime,
        synchronizationClock: CMClock?,
        clockMapper: (any RecordCaptureClockMapping)?
    ) -> CMTime? {
        guard TimelineTimeMath.isTimelineTime(rawPTS), rawPTS.value >= 0 else {
            return nil
        }
        if let clockMapper {
            return try? clockMapper.convertToHostTime(rawPTS)
        }
        if let synchronizationClock {
            return try? RecordCaptureCMClockMapper(sourceClock: synchronizationClock).convertToHostTime(rawPTS)
        }
        return try? RecordCaptureIdentityClockMapper().convertToHostTime(rawPTS)
    }

    private static func sampleAttachments(from sampleBuffer: CMSampleBuffer) -> [String: Any]? {
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[AnyHashable: Any]],
              let first = attachmentsArray.first else {
            return nil
        }
        var mapped: [String: Any] = [:]
        mapped.reserveCapacity(first.count)
        for (key, value) in first {
            if let infoKey = key as? SCStreamFrameInfo {
                mapped[infoKey.rawValue] = value
            } else if let stringKey = key as? String {
                mapped[stringKey] = value
            }
        }
        return mapped
    }

    private static func frameStatus(from attachments: [String: Any]) -> SCFrameStatus? {
        let rawValue = attachments[SCStreamFrameInfo.status.rawValue]
        if let status = rawValue as? SCFrameStatus {
            return status
        }
        if let intValue = rawValue as? Int {
            return SCFrameStatus(rawValue: intValue)
        }
        if let number = rawValue as? NSNumber {
            return SCFrameStatus(rawValue: number.intValue)
        }
        return nil
    }

    private static func displayTimeTicks(from attachments: [String: Any]) -> UInt64? {
        let rawValue = attachments[SCStreamFrameInfo.displayTime.rawValue]
        if let ticks = rawValue as? UInt64 {
            return ticks
        }
        if let ticks = rawValue as? Int64, ticks >= 0 {
            return UInt64(ticks)
        }
        if let ticks = rawValue as? Int, ticks >= 0 {
            return UInt64(ticks)
        }
        if let number = rawValue as? NSNumber {
            let value = number.int64Value
            if value >= 0 {
                return number.uint64Value
            }
        }
        return nil
    }

    private static func displayPointPixelScale(for display: SCDisplay) -> Double {
        guard display.width > 0, let mode = CGDisplayCopyDisplayMode(display.displayID) else {
            return 1.0
        }
        let scale = Double(mode.pixelWidth) / Double(display.width)
        return (scale.isFinite && scale >= 1.0) ? scale : 1.0
    }
}
