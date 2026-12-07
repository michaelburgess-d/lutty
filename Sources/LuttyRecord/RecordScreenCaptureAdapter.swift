import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import LuttyCore
import LuttyFoundation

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
    /// Display bounds in global CoreGraphics point coordinates (`.zero` when unavailable).
    public let frame: CGRect

    public init(
        displayID: CGDirectDisplayID,
        widthPoints: Int,
        heightPoints: Int,
        pointPixelScale: Double = 1.0,
        isMain: Bool = false,
        name: String? = nil,
        frame: CGRect = .zero
    ) {
        self.displayID = displayID
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.pointPixelScale = pointPixelScale
        self.isMain = isMain
        self.name = name ?? (isMain ? "Main Display (\(displayID))" : "Display \(displayID)")
        self.frame = frame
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

/// Picker-delivered `SCContentFilter` wrapper that bypasses legacy `CGPreflightScreenCaptureAccess`
/// and `SCShareableContent` enumeration on macOS 14+.
public final class RecordPrebuiltScreenFilter: Equatable, @unchecked Sendable {
    public let filter: SCContentFilter
    public let displayName: String
    public let targetKind: RecordDeviceMetadata.ScreenTargetKind
    private let contentRectOverride: CGRect?
    private let pointPixelScaleOverride: Double?

    public init(
        filter: SCContentFilter,
        displayName: String,
        targetKind: RecordDeviceMetadata.ScreenTargetKind
    ) {
        self.filter = filter
        self.displayName = displayName
        self.targetKind = targetKind
        self.contentRectOverride = nil
        self.pointPixelScaleOverride = nil
    }

    internal init(
        filter: SCContentFilter = SCContentFilter(),
        contentRectOverride: CGRect,
        pointPixelScaleOverride: Double,
        displayName: String,
        targetKind: RecordDeviceMetadata.ScreenTargetKind
    ) {
        self.filter = filter
        self.displayName = displayName
        self.targetKind = targetKind
        self.contentRectOverride = contentRectOverride
        self.pointPixelScaleOverride = pointPixelScaleOverride
    }

    public var contentRect: CGRect {
        contentRectOverride ?? filter.contentRect
    }

    public var pointPixelScale: Double {
        pointPixelScaleOverride ?? Double(filter.pointPixelScale)
    }

    public var deviceMetadata: RecordDeviceMetadata {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? "Selected Screen" : trimmed
        return RecordDeviceMetadata(
            deviceID: "picker:\(targetKind.rawValue)",
            displayName: resolvedName,
            screenTargetKind: targetKind
        )
    }

    public static func == (lhs: RecordPrebuiltScreenFilter, rhs: RecordPrebuiltScreenFilter) -> Bool {
        lhs === rhs
            || (lhs.filter === rhs.filter
                && lhs.displayName == rhs.displayName
                && lhs.targetKind == rhs.targetKind
                && lhs.contentRectOverride == rhs.contentRectOverride
                && lhs.pointPixelScaleOverride == rhs.pointPixelScaleOverride)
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
    /// When `true` (default for H.264/HEVC), captures native video-range YCbCr (`420v` + Rec.709 matrix);
    /// when `false` (for ProRes 422), keeps `32BGRA` to preserve 4:2:2 chroma.
    public let preferYCbCrPixelFormat: Bool
    /// Optional picker-supplied `SCContentFilter` bypassing legacy Screen Recording TCC preflight and
    /// `SCShareableContent` enumeration.
    public let prebuiltFilter: RecordPrebuiltScreenFilter?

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
        operationTimeout: Duration = .seconds(15),
        preferYCbCrPixelFormat: Bool = true,
        prebuiltFilter: RecordPrebuiltScreenFilter? = nil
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
        self.preferYCbCrPixelFormat = preferYCbCrPixelFormat
        self.prebuiltFilter = prebuiltFilter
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

    /// Resolves even positive pixel dimensions directly from an `SCContentFilter`'s `contentRect`
    /// and `pointPixelScale`, optionally capping the long edge at `maxLongEdge`.
    public static func resolvedPixelSize(
        fromContentRect contentRect: CGRect,
        pointPixelScale: Double,
        maxLongEdge: Int? = 3840
    ) throws -> RecordScreenPixelSize {
        try resolvedPixelSize(
            sourceWidthPoints: Double(contentRect.width),
            sourceHeightPoints: Double(contentRect.height),
            pointPixelScale: pointPixelScale,
            maxLongEdgePixels: maxLongEdge
        )
    }

    /// Returns the display whose global point bounds have the largest positive overlap area with `rect`.
    /// Uses `displayFrames[display.displayID]` when supplied, else `display.frame` when non-empty,
    /// falling back to `CGDisplayBounds(display.displayID)`.
    public static func displayWithLargestOverlap(
        for rect: CGRect,
        in displays: [RecordScreenDisplayDescriptor],
        displayFrames: [CGDirectDisplayID: CGRect] = [:]
    ) -> RecordScreenDisplayDescriptor? {
        guard !rect.isNull, !rect.isEmpty, !displays.isEmpty else { return nil }
        var bestDisplay: RecordScreenDisplayDescriptor?
        var bestArea: CGFloat = 0
        for display in displays {
            let bounds = resolvedFrame(for: display, displayFrames: displayFrames)
            let overlap = bounds.intersection(rect)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let area = overlap.width * overlap.height
            if area > bestArea || (area == bestArea && area > 0 && display.isMain && !(bestDisplay?.isMain ?? false)) {
                bestArea = area
                bestDisplay = display
            }
        }
        return bestArea > 0 ? bestDisplay : nil
    }

    /// Selects the display ID holding the largest cumulative intersection area across an application's
    /// windows, falling back to the main display (or first display) if no window intersects any display.
    public static func bestDisplayIDForApplication(
        windows: [RecordScreenWindowDescriptor],
        displays: [RecordScreenDisplayDescriptor],
        displayFrames: [CGDirectDisplayID: CGRect] = [:]
    ) -> CGDirectDisplayID? {
        guard !displays.isEmpty else { return nil }
        var bestDisplay: RecordScreenDisplayDescriptor?
        var bestArea: CGFloat = 0
        for display in displays {
            let bounds = resolvedFrame(for: display, displayFrames: displayFrames)
            var cumulativeArea: CGFloat = 0
            for window in windows {
                guard !window.frame.isNull, !window.frame.isEmpty else { continue }
                let overlap = bounds.intersection(window.frame)
                if !overlap.isNull, !overlap.isEmpty {
                    cumulativeArea += overlap.width * overlap.height
                }
            }
            if cumulativeArea > bestArea
                || (cumulativeArea == bestArea && cumulativeArea > 0 && display.isMain && !(bestDisplay?.isMain ?? false)) {
                bestArea = cumulativeArea
                bestDisplay = display
            }
        }
        if bestArea > 0, let bestDisplay {
            return bestDisplay.displayID
        }
        return displays.first(where: \.isMain)?.displayID ?? displays.first?.displayID
    }

    /// Resolves the native (uncapped) even pixel dimensions for a discovered window using the backing scale
    /// of the display with the **largest overlap area** against `window.frame` (falling back to the main
    /// display's scale, the first display's scale, or `defaultScale`).
    public static func nativePixelSize(
        for window: RecordScreenWindowDescriptor,
        displays: [RecordScreenDisplayDescriptor],
        defaultScale: Double = 2.0,
        displayFrames: [CGDirectDisplayID: CGRect] = [:]
    ) -> RecordScreenPixelSize? {
        guard window.frame.width > 0, window.frame.height > 0 else { return nil }
        let matchingDisplay = displayWithLargestOverlap(
            for: window.frame,
            in: displays,
            displayFrames: displayFrames
        ) ?? displays.first(where: \.isMain) ?? displays.first
        let scale = matchingDisplay?.pointPixelScale ?? defaultScale
        return try? resolvedPixelSize(
            sourceWidthPoints: Double(window.frame.width),
            sourceHeightPoints: Double(window.frame.height),
            pointPixelScale: scale,
            maxLongEdgePixels: nil
        )
    }

    /// Unified native (uncapped) pixel-size resolver for any `RecordScreenCaptureTarget` against a
    /// `RecordScreenShareableTargets` snapshot, using largest-overlap display matching for both
    /// `.window` and `.application(..., displayID: nil)`.
    public static func nativePixelSize(
        for target: RecordScreenCaptureTarget,
        in targets: RecordScreenShareableTargets,
        defaultScale: Double = 2.0,
        displayFrames: [CGDirectDisplayID: CGRect] = [:]
    ) -> RecordScreenPixelSize? {
        switch target {
        case let .display(displayID, _):
            return targets.display(withID: displayID)?.nativePixelSize
        case let .window(windowID):
            guard let window = targets.window(withID: windowID) else { return nil }
            return nativePixelSize(
                for: window,
                displays: targets.displays,
                defaultScale: defaultScale,
                displayFrames: displayFrames
            )
        case let .application(bundleIdentifier, processID, displayID):
            if let displayID {
                return targets.display(withID: displayID)?.nativePixelSize
            }
            let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let appWindows = targets.windows.filter { window in
                if let processID {
                    return window.ownerProcessID == processID
                }
                return !trimmedBundle.isEmpty && window.ownerBundleIdentifier == trimmedBundle
            }
            if let bestDisplayID = bestDisplayIDForApplication(
                windows: appWindows,
                displays: targets.displays,
                displayFrames: displayFrames
            ), let display = targets.display(withID: bestDisplayID) {
                return display.nativePixelSize
            }
            return targets.displays.first(where: \.isMain)?.nativePixelSize
                ?? targets.displays.first?.nativePixelSize
        }
    }

    private static func resolvedFrame(
        for display: RecordScreenDisplayDescriptor,
        displayFrames: [CGDirectDisplayID: CGRect]
    ) -> CGRect {
        if let explicit = displayFrames[display.displayID] {
            return explicit
        }
        if !display.frame.isNull, !display.frame.isEmpty {
            return display.frame
        }
        return CGDisplayBounds(display.displayID)
    }
}

// MARK: - Screen Target Discovery Seam

/// Discovery seam for enumerating shareable displays, windows, and applications.
public protocol RecordScreenTargetDiscovering: Sendable {
    func discoverTargets(
        excludingDesktopWindows: Bool,
        onScreenWindowsOnly: Bool,
        excludedDisplayIDs: Set<CGDirectDisplayID>
    ) async throws -> RecordScreenShareableTargets
}

public extension RecordScreenTargetDiscovering {
    func discoverTargets(
        excludingDesktopWindows: Bool = true,
        onScreenWindowsOnly: Bool = true,
        excludedDisplayIDs: Set<CGDirectDisplayID> = []
    ) async throws -> RecordScreenShareableTargets {
        try await discoverTargets(
            excludingDesktopWindows: excludingDesktopWindows,
            onScreenWindowsOnly: onScreenWindowsOnly,
            excludedDisplayIDs: excludedDisplayIDs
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
        onScreenWindowsOnly: Bool = true,
        excludedDisplayIDs: Set<CGDirectDisplayID> = []
    ) async throws -> RecordScreenShareableTargets {
        let status = authorizer.authorizationStatus(for: .screen)
        guard status == .authorized else {
            throw RecordCaptureAdapterError.permissionDenied(stream: .screen, status: status)
        }
        guard operationTimeout > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen discovery timeout must be positive.")
        }

        return try await RecordBoundedOperation.runBoundedOperation(
            operationTimeout,
            operationName: "discoverScreenTargets",
            stream: .screen
        ) {
            let content = try await RecordScreenCaptureHelpers.fetchShareableContent(
                excludingDesktopWindows: excludingDesktopWindows,
                onScreenWindowsOnly: onScreenWindowsOnly
            )
            return RecordScreenCaptureHelpers.buildShareableTargets(
                from: content.value,
                excludedDisplayIDs: excludedDisplayIDs.union(StreamVirtualDisplayExclusion.activeDisplayIDs)
            )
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
    private let prepareStreamObserverForTesting: (@Sendable (SCContentFilter, SCStreamConfiguration, RecordScreenPixelSize) -> Bool)?
    private let videoOutputQueue = DispatchQueue(label: "lutty.record.sck.video.output", qos: .userInitiated)
    private let audioOutputQueue = DispatchQueue(label: "lutty.record.sck.audio.output", qos: .userInitiated)
    private let stateLock = NSLock()

    private var _resolvedDeviceMetadata: RecordDeviceMetadata?
    private var _resolvedPixelSize: RecordScreenPixelSize?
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
        hostClock: any RecordCaptureHostClock = SystemRecordCaptureHostClock(),
        prepareStreamObserverForTesting: (@Sendable (SCContentFilter, SCStreamConfiguration, RecordScreenPixelSize) -> Bool)? = nil
    ) {
        self.options = options
        self.config = config
        self.authorizer = authorizer
        self.hostClock = hostClock
        self.prepareStreamObserverForTesting = prepareStreamObserverForTesting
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

    var resolvedPixelSize: RecordScreenPixelSize? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _resolvedPixelSize
    }

    func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
        if options.prebuiltFilter == nil {
            // Defense-in-depth permission check before touching SCShareableContent.
            let status = authorizer.authorizationStatus(for: .screen)
            guard status == .authorized else {
                throw RecordCaptureAdapterError.permissionDenied(stream: .screen, status: status)
            }
        }
        try RecordScreenCaptureHelpers.validateOptions(options, videoConfig: config)

        let filter: SCContentFilter
        let metadata: RecordDeviceMetadata
        let contentRect: CGRect
        let pointPixelScale: Double

        if let prebuilt = options.prebuiltFilter {
            filter = prebuilt.filter
            metadata = prebuilt.deviceMetadata
            contentRect = prebuilt.contentRect
            pointPixelScale = prebuilt.pointPixelScale
        } else {
            let timeout = options.operationTimeout
            let target = options.target
            let contentBox = try await RecordBoundedOperation.runBoundedOperation(
                timeout,
                operationName: "fetchShareableContent",
                stream: .screen
            ) {
                try await RecordScreenCaptureHelpers.fetchShareableContent(
                    excludingDesktopWindows: true,
                    onScreenWindowsOnly: false
                )
            }

            let resolved = try RecordScreenCaptureHelpers.resolveContentFilter(
                for: target,
                in: contentBox.value
            )
            filter = resolved.0
            metadata = resolved.1
            contentRect = filter.contentRect
            pointPixelScale = Double(filter.pointPixelScale)
        }

        let resolvedSize: RecordScreenPixelSize
        if let computed = try? RecordScreenCaptureSizing.resolvedPixelSize(
            fromContentRect: contentRect,
            pointPixelScale: pointPixelScale,
            maxLongEdge: options.maxLongEdgePixels
        ) {
            resolvedSize = computed
        } else {
            resolvedSize = RecordScreenPixelSize(width: config.width, height: config.height)
        }

        let scConfig = RecordScreenCaptureHelpers.makeStreamConfiguration(
            options: options,
            videoConfig: config,
            resolvedPixelSize: resolvedSize
        )

        if let observer = prepareStreamObserverForTesting, observer(filter, scConfig, resolvedSize) {
            let wasStopped = stateLock.withLock { () -> Bool in
                if stopped { return true }
                _resolvedDeviceMetadata = metadata
                _resolvedPixelSize = resolvedSize
                return false
            }
            if wasStopped {
                throw RecordCaptureAdapterError.invalidState("Screen capture backend was stopped before prepare completed.")
            }
            return
        }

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
            _resolvedPixelSize = resolvedSize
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
            try await RecordBoundedOperation.runBoundedOperation(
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
                _ = await RecordBoundedOperation.runBoundedCleanup(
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
            _ = await RecordBoundedOperation.runBoundedCleanup(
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

// MARK: - Shared Live Screen Preview Filter & Stream Config Helpers

/// Shared ScreenCaptureKit filter and low-overhead preview stream configuration helpers
/// used by live Record preview (`RecordScreenPreview`) alongside recording (`RecordScreenCaptureAdapter`).
public enum RecordScreenPreviewSupport {
    public static let maxPreviewWidth = 1920
    public static let maxPreviewHeight = 1080
    public static let defaultPreviewFrameRate: Double = 30
    public static let defaultPreviewQueueDepth: Int = 3

    /// Resolves an `SCContentFilter` and `RecordDeviceMetadata` for `target` within `content`,
    /// matching recording behavior identically (including excluding Lutty's own windows on display shares).
    public static func resolveContentFilter(
        for target: RecordScreenCaptureTarget,
        in content: SCShareableContent
    ) throws -> (filter: SCContentFilter, metadata: RecordDeviceMetadata) {
        let resolved = try RecordScreenCaptureHelpers.resolveContentFilter(for: target, in: content)
        return (filter: resolved.0, metadata: resolved.1)
    }

    /// Computes even, aspect-preserving preview pixel dimensions capped within `maxWidth × maxHeight`
    /// (default `≤ 1920×1080`), never upscaling smaller sources.
    public static func cappedPreviewPixelSize(
        widthPoints: Double,
        heightPoints: Double,
        pointPixelScale: Double = 1.0,
        maxWidth: Int = maxPreviewWidth,
        maxHeight: Int = maxPreviewHeight
    ) -> RecordScreenPixelSize {
        let capW = max(2, maxWidth - (maxWidth % 2))
        let capH = max(2, maxHeight - (maxHeight % 2))
        guard widthPoints.isFinite, widthPoints > 0,
              heightPoints.isFinite, heightPoints > 0,
              pointPixelScale.isFinite, pointPixelScale > 0 else {
            return RecordScreenPixelSize(width: min(1280, capW), height: min(720, capH))
        }
        let rawW = widthPoints * pointPixelScale
        let rawH = heightPoints * pointPixelScale
        guard rawW.isFinite, rawH.isFinite, rawW > 0, rawH > 0 else {
            return RecordScreenPixelSize(width: min(1280, capW), height: min(720, capH))
        }
        let scale = min(1.0, Double(capW) / rawW, Double(capH) / rawH)
        let scaledW = rawW * scale
        let scaledH = rawH * scale
        let evenW = min(capW, max(2, Int((scaledW / 2.0).rounded()) * 2))
        let evenH = min(capH, max(2, Int((scaledH / 2.0).rounded()) * 2))
        return RecordScreenPixelSize(width: evenW, height: evenH)
    }

    /// Caps an existing pixel size to even, aspect-preserving preview dimensions (`≤ 1920×1080`).
    public static func cappedPreviewPixelSize(
        for pixelSize: RecordScreenPixelSize,
        maxWidth: Int = maxPreviewWidth,
        maxHeight: Int = maxPreviewHeight
    ) -> RecordScreenPixelSize {
        cappedPreviewPixelSize(
            widthPoints: Double(pixelSize.width),
            heightPoints: Double(pixelSize.height),
            pointPixelScale: 1.0,
            maxWidth: maxWidth,
            maxHeight: maxHeight
        )
    }

    /// Builds a live preview `SCContentFilter` and resolved geometry/metadata from a `RecordScreenChoice`
    /// or a picker-provided `RecordPrebuiltScreenFilter`.
    public static func buildPreviewFilter(
        choice: RecordScreenChoice?,
        prebuiltFilter: RecordPrebuiltScreenFilter? = nil,
        operationTimeout: Duration = .seconds(10),
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer()
    ) async throws -> (
        filter: SCContentFilter,
        contentRect: CGRect,
        pointPixelScale: Double,
        pixelSize: RecordScreenPixelSize,
        metadata: RecordDeviceMetadata
    ) {
        if let prebuilt = prebuiltFilter {
            let contentRect = prebuilt.contentRect
            let pointPixelScale = (prebuilt.pointPixelScale.isFinite && prebuilt.pointPixelScale > 0)
                ? prebuilt.pointPixelScale
                : 1.0
            let pixelSize = cappedPreviewPixelSize(
                widthPoints: Double(contentRect.width),
                heightPoints: Double(contentRect.height),
                pointPixelScale: pointPixelScale
            )
            return (
                filter: prebuilt.filter,
                contentRect: contentRect,
                pointPixelScale: pointPixelScale,
                pixelSize: pixelSize,
                metadata: prebuilt.deviceMetadata
            )
        }
        guard let choice else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "No screen choice or prebuilt filter provided for live screen preview."
            )
        }
        return try await buildPreviewFilter(
            target: choice.captureTarget,
            prebuiltFilter: nil,
            operationTimeout: operationTimeout,
            authorizer: authorizer
        )
    }

    /// Builds a live preview `SCContentFilter` and resolved geometry/metadata from a `RecordScreenCaptureTarget`
    /// or a picker-provided `RecordPrebuiltScreenFilter`.
    public static func buildPreviewFilter(
        target: RecordScreenCaptureTarget,
        prebuiltFilter: RecordPrebuiltScreenFilter? = nil,
        operationTimeout: Duration = .seconds(10),
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer()
    ) async throws -> (
        filter: SCContentFilter,
        contentRect: CGRect,
        pointPixelScale: Double,
        pixelSize: RecordScreenPixelSize,
        metadata: RecordDeviceMetadata
    ) {
        if let prebuilt = prebuiltFilter {
            let contentRect = prebuilt.contentRect
            let pointPixelScale = (prebuilt.pointPixelScale.isFinite && prebuilt.pointPixelScale > 0)
                ? prebuilt.pointPixelScale
                : 1.0
            let pixelSize = cappedPreviewPixelSize(
                widthPoints: Double(contentRect.width),
                heightPoints: Double(contentRect.height),
                pointPixelScale: pointPixelScale
            )
            return (
                filter: prebuilt.filter,
                contentRect: contentRect,
                pointPixelScale: pointPixelScale,
                pixelSize: pixelSize,
                metadata: prebuilt.deviceMetadata
            )
        }

        let status = authorizer.authorizationStatus(for: .screen)
        guard status == .authorized else {
            throw RecordCaptureAdapterError.permissionDenied(stream: .screen, status: status)
        }
        guard operationTimeout > .zero else {
            throw RecordCaptureAdapterError.invalidConfiguration("Screen preview filter timeout must be positive.")
        }

        let contentBox = try await RecordBoundedOperation.runBoundedOperation(
            operationTimeout,
            operationName: "fetchPreviewShareableContent",
            stream: .screen
        ) {
            try await RecordScreenCaptureHelpers.fetchShareableContent(
                excludingDesktopWindows: true,
                onScreenWindowsOnly: false
            )
        }

        let resolved = try resolveContentFilter(for: target, in: contentBox.value)
        let contentRect = resolved.filter.contentRect
        let rawScale = Double(resolved.filter.pointPixelScale)
        let pointPixelScale = (rawScale.isFinite && rawScale > 0) ? rawScale : 1.0
        let pixelSize = cappedPreviewPixelSize(
            widthPoints: Double(contentRect.width),
            heightPoints: Double(contentRect.height),
            pointPixelScale: pointPixelScale
        )
        return (
            filter: resolved.filter,
            contentRect: contentRect,
            pointPixelScale: pointPixelScale,
            pixelSize: pixelSize,
            metadata: resolved.metadata
        )
    }

    /// Creates a lightweight `SCStreamConfiguration` tailored for live preview:
    /// `32BGRA`, `capturesAudio = false`, capped to `maxWidth × maxHeight` (default `≤ 1920×1080`,
    /// allowing up to `3840×2160` when explicitly requested) even dimensions preserving aspect,
    /// `30 fps` default, `queueDepth = 3`, `scalesToFit = true`, and `preservesAspectRatio = true`.
    public static func makePreviewStreamConfiguration(
        pixelSize: RecordScreenPixelSize,
        showsCursor: Bool = true,
        frameRate: Double = defaultPreviewFrameRate,
        maxWidth: Int = maxPreviewWidth,
        maxHeight: Int = maxPreviewHeight
    ) -> SCStreamConfiguration {
        let clampedMaxW = max(2, min(3840, maxWidth))
        let clampedMaxH = max(2, min(2160, maxHeight))
        let capped = cappedPreviewPixelSize(for: pixelSize, maxWidth: clampedMaxW, maxHeight: clampedMaxH)
        let scConfig = SCStreamConfiguration()
        scConfig.width = capped.width
        scConfig.height = capped.height
        scConfig.scalesToFit = true
        scConfig.preservesAspectRatio = true
        scConfig.pixelFormat = kCVPixelFormatType_32BGRA
        scConfig.showsCursor = showsCursor
        scConfig.capturesAudio = false
        scConfig.queueDepth = defaultPreviewQueueDepth
        let safeFPS = (frameRate.isFinite && frameRate > 0) ? min(60.0, frameRate) : defaultPreviewFrameRate
        let ticks = max(1, Int64((120_000.0 / safeFPS).rounded()))
        scConfig.minimumFrameInterval = CMTime(value: ticks, timescale: 120_000)
        if #available(macOS 15.0, *) {
            scConfig.colorSpaceName = CGColorSpace.sRGB
        } else {
            scConfig.colorSpaceName = CGColorSpace.itur_709
        }
        return scConfig
    }
}

// MARK: - Testable Sample Extraction, Config, & Error Mapping Helpers

internal enum RecordScreenCaptureHelpers {
    internal typealias PreconvertedClockMapper = RecordPreconvertedClockMapper

    internal struct ExtractedScreenFrame: @unchecked Sendable {
        let pixelBuffer: CVPixelBuffer
        let rawPresentationTime: CMTime
        let hostTime: CMTime
        let hostNanoseconds: Int64

        var clockMapper: RecordPreconvertedClockMapper {
            RecordPreconvertedClockMapper(hostTime: hostTime)
        }
    }

    internal struct ExtractedScreenAudio: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
        let rawPresentationTime: CMTime
        let hostTime: CMTime
        let hostNanoseconds: Int64

        var clockMapper: RecordPreconvertedClockMapper {
            RecordPreconvertedClockMapper(hostTime: hostTime)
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
        try RecordAudioBufferExtractor.copyAudioPCMBuffer(from: sampleBuffer, stream: .screen)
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
        if options.prebuiltFilter == nil, case let .application(bundleIdentifier, processID, _) = options.target {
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

    internal static func filterDisplays(
        _ displays: [RecordScreenDisplayDescriptor],
        excluding excludedDisplayIDs: Set<CGDirectDisplayID> = [],
        includeVirtualDisplayExclusions: Bool = true
    ) -> [RecordScreenDisplayDescriptor] {
        let effectiveExcluded = includeVirtualDisplayExclusions
            ? excludedDisplayIDs.union(StreamVirtualDisplayExclusion.activeDisplayIDs)
            : excludedDisplayIDs
        guard !effectiveExcluded.isEmpty else { return displays }
        return displays.filter { !effectiveExcluded.contains($0.displayID) }
    }

    internal static func buildShareableTargets(
        from content: SCShareableContent,
        excludedDisplayIDs: Set<CGDirectDisplayID> = []
    ) -> RecordScreenShareableTargets {
        let mainDisplayID = CGMainDisplayID()
        let rawDisplays = content.displays.map { display -> RecordScreenDisplayDescriptor in
            let scale = displayPointPixelScale(for: display)
            return RecordScreenDisplayDescriptor(
                displayID: display.displayID,
                widthPoints: display.width,
                heightPoints: display.height,
                pointPixelScale: scale,
                isMain: display.displayID == mainDisplayID,
                frame: display.frame
            )
        }
        let effectiveExcluded = excludedDisplayIDs.union(StreamVirtualDisplayExclusion.activeDisplayIDs)
        let displays = filterDisplays(rawDisplays, excluding: effectiveExcluded)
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
            guard !StreamVirtualDisplayExclusion.isExcluded(displayID) else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Lutty's virtual Stream display cannot be captured as a screen source."
                )
            }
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
                guard !StreamVirtualDisplayExclusion.isExcluded(displayID) else {
                    throw RecordCaptureAdapterError.invalidConfiguration(
                        "Lutty's virtual Stream display cannot be captured as a screen source."
                    )
                }
                targetDisplay = content.displays.first { $0.displayID == displayID }
            } else {
                let eligibleDisplays = content.displays.filter { !StreamVirtualDisplayExclusion.isExcluded($0.displayID) }
                let matchingPIDs = Set(matchingApps.map(\.processID))
                let appWindows = content.windows.compactMap { window -> RecordScreenWindowDescriptor? in
                    guard let ownerPID = window.owningApplication?.processID,
                          matchingPIDs.contains(ownerPID) else {
                        return nil
                    }
                    return RecordScreenWindowDescriptor(
                        windowID: window.windowID,
                        title: window.title,
                        ownerName: window.owningApplication?.applicationName,
                        ownerBundleIdentifier: window.owningApplication?.bundleIdentifier,
                        ownerProcessID: ownerPID,
                        frame: window.frame,
                        isOnScreen: window.isOnScreen,
                        isActive: window.isActive
                    )
                }
                let mainID = CGMainDisplayID()
                let displayDescriptors = eligibleDisplays.map { display in
                    RecordScreenDisplayDescriptor(
                        displayID: display.displayID,
                        widthPoints: display.width,
                        heightPoints: display.height,
                        pointPixelScale: displayPointPixelScale(for: display),
                        isMain: display.displayID == mainID,
                        frame: display.frame
                    )
                }
                let displayFrames = Dictionary(
                    uniqueKeysWithValues: eligibleDisplays.map { ($0.displayID, $0.frame) }
                )
                if let bestDisplayID = RecordScreenCaptureSizing.bestDisplayIDForApplication(
                    windows: appWindows,
                    displays: displayDescriptors,
                    displayFrames: displayFrames
                ) {
                    targetDisplay = eligibleDisplays.first { $0.displayID == bestDisplayID }
                } else {
                    targetDisplay = eligibleDisplays.first { $0.displayID == mainID } ?? eligibleDisplays.first
                }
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
        videoConfig: RecordCaptureVideoConfig,
        resolvedPixelSize: RecordScreenPixelSize? = nil
    ) -> SCStreamConfiguration {
        let scConfig = SCStreamConfiguration()
        scConfig.width = resolvedPixelSize?.width ?? videoConfig.width
        scConfig.height = resolvedPixelSize?.height ?? videoConfig.height
        scConfig.scalesToFit = true
        scConfig.preservesAspectRatio = true
        scConfig.captureResolution = .best
        if options.preferYCbCrPixelFormat {
            scConfig.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            scConfig.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        } else {
            scConfig.pixelFormat = kCVPixelFormatType_32BGRA
        }
        scConfig.showsCursor = options.showsCursor
        scConfig.queueDepth = options.queueDepth
        let ticks = max(1, Int64((120_000.0 / options.frameRate).rounded()))
        scConfig.minimumFrameInterval = CMTime(value: ticks, timescale: 120_000)
        if options.colorSpace == .sRGB {
            if #available(macOS 15.0, *) {
                scConfig.colorSpaceName = CGColorSpace.sRGB
            } else {
                scConfig.colorSpaceName = CGColorSpace.itur_709
            }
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
