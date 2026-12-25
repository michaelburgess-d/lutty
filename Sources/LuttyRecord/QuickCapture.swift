import CoreGraphics
import Foundation
import LuttyCore

/// Quick Capture invocation modes exposed by the Menu Bar Companion, global shortcuts, and CLI (Plan 118).
public enum QuickCaptureMode: String, CaseIterable, Codable, Hashable, Sendable {
    case last
    case desktop
    case all
    case frontmostWindow

    public var displayTitle: String {
        switch self {
        case .last: "Record 'til Stop"
        case .desktop: "Record Desktop"
        case .all: "Record All Sources"
        case .frontmostWindow: "Record Frontmost Window"
        }
    }

    public var cliName: String {
        switch self {
        case .last: "last"
        case .desktop: "desktop"
        case .all: "all"
        case .frontmostWindow: "window"
        }
    }

    public init?(cliName: String) {
        switch cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "last":
            self = .last
        case "desktop":
            self = .desktop
        case "all":
            self = .all
        case "window", "frontmostwindow", "frontmost-window":
            self = .frontmostWindow
        default:
            return nil
        }
    }
}

/// Action taken after a Quick Capture take finishes (matches `record.menuBar.afterCapture`).
public enum MenuBarAfterCaptureAction: String, CaseIterable, Codable, Hashable, Sendable {
    case review
    case composite
    case stayHidden

    public var displayTitle: String {
        switch self {
        case .review: "Open Review"
        case .composite: "Open in Composite"
        case .stayHidden: "Stay Hidden"
        }
    }
}

/// Action taken when media files are dropped onto the Menu Bar icon (matches `record.menuBar.dropAction`).
public enum MenuBarDropAction: String, CaseIterable, Codable, Hashable, Sendable {
    case open
    case enhance
    case enhanceExport
    case quickExport

    public var displayTitle: String {
        switch self {
        case .open: "Open in Lutty"
        case .enhance: "Enhance"
        case .enhanceExport: "Enhance & Export"
        case .quickExport: "Quick Export"
        }
    }
}

/// Action triggered when Option-clicking the Menu Bar icon (matches `record.menuBar.optionClickAction`).
public enum MenuBarOptionClickAction: String, CaseIterable, Codable, Hashable, Sendable {
    case recordLast
    case toggleOnAir
    case openLutty

    public var displayTitle: String {
        switch self {
        case .recordLast: "Record 'til Stop"
        case .toggleOnAir: "Go Off Air, or Show Live Controls"
        case .openLutty: "Open Lutty"
        }
    }
}

/// Permission snapshot across Camera, Microphone, and Screen Recording for Quick Capture resolution.
public struct QuickCapturePermissions: Equatable, Sendable {
    public var camera: RecordCaptureAuthorizationStatus
    public var microphone: RecordCaptureAuthorizationStatus
    public var screen: RecordCaptureAuthorizationStatus

    public init(
        camera: RecordCaptureAuthorizationStatus = .authorized,
        microphone: RecordCaptureAuthorizationStatus = .authorized,
        screen: RecordCaptureAuthorizationStatus = .authorized
    ) {
        self.camera = camera
        self.microphone = microphone
        self.screen = screen
    }
}

/// Pure, hardware-independent environment snapshot consumed by `QuickCaptureResolver`.
public struct QuickCaptureEnvironment: Equatable, Sendable {
    public var cameras: [RecordCaptureDeviceDescriptor]
    public var microphones: [RecordCaptureDeviceDescriptor]
    public var screenTargets: RecordScreenShareableTargets
    public var permissions: QuickCapturePermissions
    public var frontmostWindowID: CGWindowID?
    public var existingTakeNumbers: [Int]
    public var date: Date
    public var timeZone: TimeZone

    public init(
        cameras: [RecordCaptureDeviceDescriptor] = [],
        microphones: [RecordCaptureDeviceDescriptor] = [],
        screenTargets: RecordScreenShareableTargets = RecordScreenShareableTargets(),
        permissions: QuickCapturePermissions = QuickCapturePermissions(),
        frontmostWindowID: CGWindowID? = nil,
        existingTakeNumbers: [Int] = [],
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) {
        self.cameras = cameras
        self.microphones = microphones
        self.screenTargets = screenTargets
        self.permissions = permissions
        self.frontmostWindowID = frontmostWindowID
        self.existingTakeNumbers = existingTakeNumbers
        self.date = date
        self.timeZone = timeZone
    }
}

/// Non-fatal source gap reported when a requested or expected stream is skipped without silent substitution.
public struct QuickCaptureGap: Equatable, Sendable {
    public var stream: RecordStreamKind
    public var requestedID: String?
    public var message: String

    public init(
        stream: RecordStreamKind,
        requestedID: String? = nil,
        message: String
    ) {
        self.stream = stream
        self.requestedID = requestedID
        self.message = message
    }
}

/// Resolved Quick Capture settings, devices, gaps, and byte-identical `RecordPlan`.
public struct QuickCaptureResolution: Equatable, Sendable {
    public var mode: QuickCaptureMode
    public var settings: RecordPlanSettings
    public var plan: RecordPlan
    public var camera: RecordCaptureDeviceDescriptor?
    public var microphone: RecordCaptureDeviceDescriptor?
    public var screenDisplay: RecordScreenDisplayDescriptor?
    public var screenWindow: RecordScreenWindowDescriptor?
    public var gaps: [QuickCaptureGap]
    public var summary: String

    public init(
        mode: QuickCaptureMode,
        settings: RecordPlanSettings,
        plan: RecordPlan,
        camera: RecordCaptureDeviceDescriptor? = nil,
        microphone: RecordCaptureDeviceDescriptor? = nil,
        screenDisplay: RecordScreenDisplayDescriptor? = nil,
        screenWindow: RecordScreenWindowDescriptor? = nil,
        gaps: [QuickCaptureGap] = [],
        summary: String
    ) {
        self.mode = mode
        self.settings = settings
        self.plan = plan
        self.camera = camera
        self.microphone = microphone
        self.screenDisplay = screenDisplay
        self.screenWindow = screenWindow
        self.gaps = gaps
        self.summary = summary
    }
}

/// Actionable failure returned when Quick Capture cannot resolve a valid source set or plan.
public enum QuickCaptureFailure: Error, Equatable, Sendable, LocalizedError {
    case noSourcesAvailable(String)
    /// Some of the sources used last time aren't there. Nothing starts, because a lesson without its sound or screen
    /// can't be put right afterwards.
    case sourceMissing([QuickCaptureGap])
    case permissionRequired(String)
    case invalidPlan(String)

    public var errorDescription: String? {
        switch self {
        case let .noSourcesAvailable(message): message
        case let .sourceMissing(gaps): gaps.map(\.message).joined(separator: "; ")
        case let .permissionRequired(message): message
        case let .invalidPlan(message): message
        }
    }
}

/// Availability summary for a Quick Capture mode in menus, tooltips, and CLI status output.
public struct QuickCaptureAvailability: Equatable, Sendable {
    public var mode: QuickCaptureMode
    public var isAvailable: Bool
    public var disabledReason: String?
    public var summary: String?
    public var gaps: [QuickCaptureGap]

    public init(
        mode: QuickCaptureMode,
        isAvailable: Bool,
        disabledReason: String? = nil,
        summary: String? = nil,
        gaps: [QuickCaptureGap] = []
    ) {
        self.mode = mode
        self.isAvailable = isAvailable
        self.disabledReason = disabledReason
        self.summary = summary
        self.gaps = gaps
    }
}

/// Pure Quick Capture resolver turning saved Capture settings and a live device/permission snapshot
/// into a resolved source set and canonical `RecordPlan` without silent device substitution (Plan 118).
public enum QuickCaptureResolver {
    public static func resolve(
        mode: QuickCaptureMode,
        savedSettings: RecordPlanSettings,
        environment: QuickCaptureEnvironment,
        folderOverride: URL? = nil,
        nameOverride: String? = nil,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> Result<QuickCaptureResolution, QuickCaptureFailure> {
        var resolvedSettings = savedSettings
        if let folderOverride {
            resolvedSettings.sessionsFolder = folderOverride
        }
        if let nameOverride, let trimmed = trimmedNonEmpty(nameOverride) {
            resolvedSettings.name = trimmed
        }

        let connectedCameras = environment.cameras.filter { $0.kind == .camera && $0.isConnected }
        let connectedMicrophones = environment.microphones.filter { $0.kind == .microphone && $0.isConnected }

        var resolvedCamera: RecordCaptureDeviceDescriptor?
        var resolvedMicrophone: RecordCaptureDeviceDescriptor?
        var resolvedDisplay: RecordScreenDisplayDescriptor?
        var resolvedWindow: RecordScreenWindowDescriptor?
        var resolvedApplication: RecordScreenApplicationDescriptor?
        var screenPixelSize: RecordScreenPixelSize?
        var gaps: [QuickCaptureGap] = []

        switch mode {
        case .last:
            let requestedCameraID = trimmedNonEmpty(savedSettings.cameraDeviceID)
            let requestedMicrophoneID = trimmedNonEmpty(savedSettings.microphoneDeviceID)
            let requestedScreen = savedSettings.screen

            guard requestedCameraID != nil || requestedMicrophoneID != nil || requestedScreen != nil else {
                return .failure(
                    .noSourcesAvailable("No previous capture sources saved. Choose sources in Record › Capture first.")
                )
            }

            var permissionReasons: [String] = []

            if let camID = requestedCameraID {
                if isPermissionBlocked(environment.permissions.camera) {
                    resolvedSettings.cameraDeviceID = nil
                    let message = "Camera permission required"
                    gaps.append(QuickCaptureGap(stream: .camera, requestedID: camID, message: message))
                    permissionReasons.append(message)
                } else if let matched = connectedCameras.first(where: { $0.id == camID }) {
                    resolvedCamera = matched
                    resolvedSettings.cameraDeviceID = matched.id
                } else {
                    // Plan 118: never silently substitute an unplugged device in `.last`.
                    resolvedSettings.cameraDeviceID = nil
                    let label = environment.cameras.first(where: { $0.id == camID })?.name ?? camID
                    gaps.append(
                        QuickCaptureGap(
                            stream: .camera,
                            requestedID: camID,
                            message: "Saved camera '\(label)' is unavailable"
                        )
                    )
                }
            } else {
                resolvedSettings.cameraDeviceID = nil
            }

            if let micID = requestedMicrophoneID {
                if isPermissionBlocked(environment.permissions.microphone) {
                    resolvedSettings.microphoneDeviceID = nil
                    let message = "Microphone permission required"
                    gaps.append(QuickCaptureGap(stream: .microphone, requestedID: micID, message: message))
                    permissionReasons.append(message)
                } else if let matched = connectedMicrophones.first(where: { $0.id == micID }) {
                    resolvedMicrophone = matched
                    resolvedSettings.microphoneDeviceID = matched.id
                } else {
                    resolvedSettings.microphoneDeviceID = nil
                    let label = environment.microphones.first(where: { $0.id == micID })?.name ?? micID
                    gaps.append(
                        QuickCaptureGap(
                            stream: .microphone,
                            requestedID: micID,
                            message: "Saved microphone '\(label)' is unavailable"
                        )
                    )
                }
            } else {
                resolvedSettings.microphoneDeviceID = nil
            }

            if let screenChoice = requestedScreen {
                if isPermissionBlocked(environment.permissions.screen) {
                    resolvedSettings.screen = nil
                    let message = "Screen Recording permission required"
                    gaps.append(
                        QuickCaptureGap(
                            stream: .screen,
                            requestedID: screenChoiceID(screenChoice),
                            message: message
                        )
                    )
                    permissionReasons.append(message)
                } else {
                    switch screenChoice {
                    case let .display(id):
                        if let display = environment.screenTargets.display(withID: CGDirectDisplayID(id)) {
                            resolvedDisplay = display
                            resolvedSettings.screen = screenChoice
                            screenPixelSize = display.nativePixelSize
                        } else {
                            resolvedSettings.screen = nil
                            if environment.permissions.screen == .notDetermined
                                && environment.screenTargets.displays.isEmpty {
                                let message = "Screen Recording permission required"
                                gaps.append(QuickCaptureGap(stream: .screen, requestedID: "display:\(id)", message: message))
                                permissionReasons.append(message)
                            } else {
                                gaps.append(
                                    QuickCaptureGap(
                                        stream: .screen,
                                        requestedID: "display:\(id)",
                                        message: "Saved display \(id) is unavailable"
                                    )
                                )
                            }
                        }

                    case let .window(id):
                        if let window = environment.screenTargets.window(withID: CGWindowID(id)) {
                            resolvedWindow = window
                            resolvedSettings.screen = screenChoice
                            screenPixelSize = pixelSize(for: window, displays: environment.screenTargets.displays)
                        } else {
                            resolvedSettings.screen = nil
                            if environment.permissions.screen == .notDetermined
                                && environment.screenTargets.windows.isEmpty {
                                let message = "Screen Recording permission required"
                                gaps.append(QuickCaptureGap(stream: .screen, requestedID: "window:\(id)", message: message))
                                permissionReasons.append(message)
                            } else {
                                gaps.append(
                                    QuickCaptureGap(
                                        stream: .screen,
                                        requestedID: "window:\(id)",
                                        message: "Saved window \(id) is unavailable"
                                    )
                                )
                            }
                        }

                    case let .application(bundleIdentifier, displayID):
                        let appMatch = environment.screenTargets.application(bundleIdentifier: bundleIdentifier)
                        let displayMatch: RecordScreenDisplayDescriptor?
                        let displayOK: Bool
                        if let displayID {
                            displayMatch = environment.screenTargets.display(withID: CGDirectDisplayID(displayID))
                            displayOK = displayMatch != nil
                        } else {
                            displayMatch = environment.screenTargets.displays.first(where: \.isMain)
                                ?? environment.screenTargets.displays.first
                            displayOK = true
                        }
                        if let appMatch, displayOK {
                            resolvedApplication = appMatch
                            resolvedDisplay = displayMatch
                            resolvedSettings.screen = screenChoice
                            screenPixelSize = displayMatch?.nativePixelSize
                        } else {
                            resolvedSettings.screen = nil
                            if environment.permissions.screen == .notDetermined
                                && environment.screenTargets.applications.isEmpty {
                                let message = "Screen Recording permission required"
                                gaps.append(
                                    QuickCaptureGap(
                                        stream: .screen,
                                        requestedID: "application:\(bundleIdentifier)",
                                        message: message
                                    )
                                )
                                permissionReasons.append(message)
                            } else {
                                gaps.append(
                                    QuickCaptureGap(
                                        stream: .screen,
                                        requestedID: "application:\(bundleIdentifier)",
                                        message: "Saved application '\(bundleIdentifier)' is unavailable"
                                    )
                                )
                            }
                        }
                    }
                }
            } else {
                resolvedSettings.screen = nil
            }

            if resolvedSettings.screen == nil {
                resolvedSettings.systemAudio = false
            }
            if resolvedSettings.microphoneDeviceID == nil {
                resolvedSettings.separateVoiceFile = false
            }

            if !gaps.isEmpty {
                return .failure(permissionReasons.count == gaps.count
                    ? .permissionRequired(permissionReasons.joined(separator: "; "))
                    : .sourceMissing(gaps))
            }

        case .desktop:
            if isPermissionBlocked(environment.permissions.screen) {
                return .failure(.permissionRequired("Screen Recording permission required"))
            }
            guard let display = environment.screenTargets.displays.first(where: \.isMain)
                ?? environment.screenTargets.displays.first else {
                if environment.permissions.screen == .notDetermined {
                    return .failure(.permissionRequired("Screen Recording permission required"))
                }
                return .failure(.noSourcesAvailable("no display found"))
            }

            resolvedSettings.cameraDeviceID = nil
            resolvedDisplay = display
            resolvedSettings.screen = .display(id: UInt32(display.displayID))
            screenPixelSize = display.nativePixelSize

            if !isPermissionBlocked(environment.permissions.microphone) {
                let mic = preferredConnectedDevice(
                    savedID: savedSettings.microphoneDeviceID,
                    connected: connectedMicrophones
                )
                resolvedMicrophone = mic
                resolvedSettings.microphoneDeviceID = mic?.id
                if mic == nil, let savedID = trimmedNonEmpty(savedSettings.microphoneDeviceID) {
                    gaps.append(QuickCaptureGap(stream: .microphone, requestedID: savedID,
                                                message: "Saved microphone '\(savedID)' is unavailable"))
                }
            } else {
                resolvedSettings.microphoneDeviceID = nil
            }
            if resolvedSettings.microphoneDeviceID == nil {
                resolvedSettings.separateVoiceFile = false
            }

        case .frontmostWindow:
            if isPermissionBlocked(environment.permissions.screen) {
                return .failure(.permissionRequired("Screen Recording permission required"))
            }

            let window: RecordScreenWindowDescriptor?
            if let requestedWindowID = environment.frontmostWindowID {
                window = environment.screenTargets.window(withID: requestedWindowID)
            } else {
                window = environment.screenTargets.windows.first(where: { $0.isOnScreen && $0.isActive })
                    ?? environment.screenTargets.windows.first(where: \.isOnScreen)
                    ?? environment.screenTargets.windows.first
            }

            guard let resolved = window else {
                if environment.permissions.screen == .notDetermined
                    && environment.screenTargets.windows.isEmpty {
                    return .failure(.permissionRequired("Screen Recording permission required"))
                }
                return .failure(.noSourcesAvailable("no shareable window found"))
            }

            resolvedSettings.cameraDeviceID = nil
            resolvedWindow = resolved
            resolvedSettings.screen = .window(id: UInt32(resolved.windowID))
            screenPixelSize = pixelSize(for: resolved, displays: environment.screenTargets.displays)

            if !isPermissionBlocked(environment.permissions.microphone) {
                let mic = preferredConnectedDevice(
                    savedID: savedSettings.microphoneDeviceID,
                    connected: connectedMicrophones
                )
                resolvedMicrophone = mic
                resolvedSettings.microphoneDeviceID = mic?.id
                if mic == nil, let savedID = trimmedNonEmpty(savedSettings.microphoneDeviceID) {
                    gaps.append(QuickCaptureGap(stream: .microphone, requestedID: savedID,
                                                message: "Saved microphone '\(savedID)' is unavailable"))
                }
            } else {
                resolvedSettings.microphoneDeviceID = nil
            }
            if resolvedSettings.microphoneDeviceID == nil {
                resolvedSettings.separateVoiceFile = false
            }

        case .all:
            var permissionReasons: [String] = []

            if isPermissionBlocked(environment.permissions.camera) {
                resolvedSettings.cameraDeviceID = nil
                let message = "Camera permission required"
                gaps.append(
                    QuickCaptureGap(
                        stream: .camera,
                        requestedID: trimmedNonEmpty(savedSettings.cameraDeviceID),
                        message: message
                    )
                )
                permissionReasons.append(message)
            } else if let camera = preferredConnectedDevice(
                savedID: savedSettings.cameraDeviceID,
                connected: connectedCameras
            ) {
                resolvedCamera = camera
                resolvedSettings.cameraDeviceID = camera.id
            } else {
                resolvedSettings.cameraDeviceID = nil
                gaps.append(
                    QuickCaptureGap(
                        stream: .camera,
                        requestedID: trimmedNonEmpty(savedSettings.cameraDeviceID),
                        message: "no camera found"
                    )
                )
            }

            if isPermissionBlocked(environment.permissions.screen) {
                resolvedSettings.screen = nil
                let message = "Screen Recording permission required"
                gaps.append(
                    QuickCaptureGap(
                        stream: .screen,
                        requestedID: savedSettings.screen.map(screenChoiceID),
                        message: message
                    )
                )
                permissionReasons.append(message)
            } else {
                let matchedSavedScreen = resolveExistingScreen(
                    choice: savedSettings.screen,
                    targets: environment.screenTargets
                )
                if let matched = matchedSavedScreen {
                    resolvedSettings.screen = matched.choice
                    resolvedDisplay = matched.display
                    resolvedWindow = matched.window
                    resolvedApplication = matched.application
                    screenPixelSize = matched.pixelSize
                } else if let missing = savedSettings.screen, environment.permissions.screen != .notDetermined {
                    // Never the whole desktop in place of the window or display someone chose.
                    resolvedSettings.screen = nil
                    let id = screenChoiceID(missing)
                    gaps.append(QuickCaptureGap(stream: .screen, requestedID: id, message: "Saved screen '\(id)' is unavailable"))
                } else if let mainDisplay = environment.screenTargets.displays.first(where: \.isMain)
                    ?? environment.screenTargets.displays.first {
                    resolvedDisplay = mainDisplay
                    resolvedSettings.screen = .display(id: UInt32(mainDisplay.displayID))
                    screenPixelSize = mainDisplay.nativePixelSize
                } else {
                    resolvedSettings.screen = nil
                    if environment.permissions.screen == .notDetermined {
                        let message = "Screen Recording permission required"
                        gaps.append(QuickCaptureGap(stream: .screen, requestedID: nil, message: message))
                        permissionReasons.append(message)
                    } else {
                        gaps.append(QuickCaptureGap(stream: .screen, requestedID: nil, message: "no display found"))
                    }
                }
            }

            if isPermissionBlocked(environment.permissions.microphone) {
                resolvedSettings.microphoneDeviceID = nil
                let message = "Microphone permission required"
                gaps.append(
                    QuickCaptureGap(
                        stream: .microphone,
                        requestedID: trimmedNonEmpty(savedSettings.microphoneDeviceID),
                        message: message
                    )
                )
                permissionReasons.append(message)
            } else if let microphone = preferredConnectedDevice(
                savedID: savedSettings.microphoneDeviceID,
                connected: connectedMicrophones
            ) {
                resolvedMicrophone = microphone
                resolvedSettings.microphoneDeviceID = microphone.id
            } else {
                resolvedSettings.microphoneDeviceID = nil
                gaps.append(
                    QuickCaptureGap(
                        stream: .microphone,
                        requestedID: trimmedNonEmpty(savedSettings.microphoneDeviceID),
                        message: "no microphone found"
                    )
                )
            }

            if resolvedSettings.screen == nil {
                resolvedSettings.systemAudio = false
            }
            if resolvedSettings.microphoneDeviceID == nil {
                resolvedSettings.separateVoiceFile = false
            }

            if resolvedSettings.cameraDeviceID == nil
                && resolvedSettings.microphoneDeviceID == nil
                && resolvedSettings.screen == nil {
                if !permissionReasons.isEmpty && permissionReasons.count == gaps.count {
                    return .failure(.permissionRequired(permissionReasons.joined(separator: "; ")))
                }
                return .failure(.noSourcesAvailable("no camera, screen or microphone available"))
            }
        }

        let plan: RecordPlan
        do {
            plan = try withoutActuallyEscaping(fileExists) { escapingFileExists in
                try RecordPlanner.plan(
                    resolvedSettings,
                    camera: resolvedCamera,
                    screenPixelSize: screenPixelSize,
                    existingTakeNumbers: environment.existingTakeNumbers,
                    date: environment.date,
                    timeZone: environment.timeZone,
                    fileExists: { path in escapingFileExists(URL(fileURLWithPath: path)) }
                )
            }
        } catch {
            return .failure(.invalidPlan(error.localizedDescription))
        }

        let summary = formatSummary(
            camera: resolvedCamera,
            display: resolvedDisplay,
            window: resolvedWindow,
            application: resolvedApplication,
            microphone: resolvedMicrophone,
            gaps: gaps
        )

        return .success(
            QuickCaptureResolution(
                mode: mode,
                settings: resolvedSettings,
                plan: plan,
                camera: resolvedCamera,
                microphone: resolvedMicrophone,
                screenDisplay: resolvedDisplay,
                screenWindow: resolvedWindow,
                gaps: gaps,
                summary: summary
            )
        )
    }

    public static func availability(
        mode: QuickCaptureMode,
        savedSettings: RecordPlanSettings,
        environment: QuickCaptureEnvironment
    ) -> QuickCaptureAvailability {
        switch resolve(mode: mode, savedSettings: savedSettings, environment: environment) {
        case let .success(resolution):
            return QuickCaptureAvailability(
                mode: mode,
                isAvailable: true,
                disabledReason: nil,
                summary: resolution.summary,
                gaps: resolution.gaps
            )
        case let .failure(failure):
            return QuickCaptureAvailability(
                mode: mode,
                isAvailable: false,
                disabledReason: failure.localizedDescription,
                summary: nil,
                gaps: []
            )
        }
    }

    // MARK: - Private Helpers

    private static func isPermissionBlocked(_ status: RecordCaptureAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// The saved device, or the default when none was saved. A saved one that isn't there is never swapped for another.
    private static func preferredConnectedDevice(
        savedID: String?,
        connected: [RecordCaptureDeviceDescriptor]
    ) -> RecordCaptureDeviceDescriptor? {
        if let savedID = trimmedNonEmpty(savedID) {
            return connected.first(where: { $0.id == savedID })
        }
        return connected.first(where: \.isDefault) ?? connected.first
    }

    private static func screenChoiceID(_ choice: RecordScreenChoice) -> String {
        switch choice {
        case let .display(id): "display:\(id)"
        case let .window(id): "window:\(id)"
        case let .application(bundleIdentifier, _): "application:\(bundleIdentifier)"
        }
    }

    private struct ResolvedScreenMatch {
        let choice: RecordScreenChoice
        let display: RecordScreenDisplayDescriptor?
        let window: RecordScreenWindowDescriptor?
        let application: RecordScreenApplicationDescriptor?
        let pixelSize: RecordScreenPixelSize?
    }

    private static func resolveExistingScreen(
        choice: RecordScreenChoice?,
        targets: RecordScreenShareableTargets
    ) -> ResolvedScreenMatch? {
        guard let choice else { return nil }
        switch choice {
        case let .display(id):
            guard let display = targets.display(withID: CGDirectDisplayID(id)) else { return nil }
            return ResolvedScreenMatch(
                choice: choice,
                display: display,
                window: nil,
                application: nil,
                pixelSize: display.nativePixelSize
            )
        case let .window(id):
            guard let window = targets.window(withID: CGWindowID(id)) else { return nil }
            return ResolvedScreenMatch(
                choice: choice,
                display: nil,
                window: window,
                application: nil,
                pixelSize: pixelSize(for: window, displays: targets.displays)
            )
        case let .application(bundleIdentifier, displayID):
            guard let app = targets.application(bundleIdentifier: bundleIdentifier) else { return nil }
            let display: RecordScreenDisplayDescriptor?
            if let displayID {
                guard let matchedDisplay = targets.display(withID: CGDirectDisplayID(displayID)) else { return nil }
                display = matchedDisplay
            } else {
                display = targets.displays.first(where: \.isMain) ?? targets.displays.first
            }
            return ResolvedScreenMatch(
                choice: choice,
                display: display,
                window: nil,
                application: app,
                pixelSize: display?.nativePixelSize
            )
        }
    }

    private static func pixelSize(
        for window: RecordScreenWindowDescriptor,
        displays: [RecordScreenDisplayDescriptor]
    ) -> RecordScreenPixelSize? {
        guard window.frame.width.isFinite, window.frame.height.isFinite,
              window.frame.width > 0, window.frame.height > 0 else {
            return nil
        }
        let scale = displays
            .first(where: { $0.frame != .zero && $0.frame.intersects(window.frame) })?.pointPixelScale
            ?? displays.first(where: \.isMain)?.pointPixelScale
            ?? displays.first?.pointPixelScale
            ?? 1.0
        let clampedScale = (scale.isFinite && scale > 0) ? scale : 1.0
        let width = max(2, Int((Double(window.frame.width) * clampedScale / 2.0).rounded()) * 2)
        let height = max(2, Int((Double(window.frame.height) * clampedScale / 2.0).rounded()) * 2)
        return RecordScreenPixelSize(width: width, height: height)
    }

    private static func formatSummary(
        camera: RecordCaptureDeviceDescriptor?,
        display: RecordScreenDisplayDescriptor?,
        window: RecordScreenWindowDescriptor?,
        application: RecordScreenApplicationDescriptor?,
        microphone: RecordCaptureDeviceDescriptor?,
        gaps: [QuickCaptureGap]
    ) -> String {
        var parts: [String] = []
        if let camera {
            parts.append(camera.name)
        }
        if let application {
            parts.append(application.name)
        } else if let window {
            parts.append(window.displayName)
        } else if let display {
            parts.append(display.name)
        }
        if let microphone {
            parts.append(microphone.name)
        }
        let sourcesText = parts.joined(separator: " + ")
        guard !gaps.isEmpty else { return sourcesText }
        let gapText = gaps.map(\.message).joined(separator: "; ")
        return "\(sourcesText) (\(gapText))"
    }
}
