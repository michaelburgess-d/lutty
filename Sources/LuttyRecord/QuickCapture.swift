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
    case permissionRequired([RecordStreamKind])
    case invalidPlan(String)

    public var errorDescription: String? {
        switch self {
        case let .noSourcesAvailable(message): message
        case let .sourceMissing(gaps): gaps.map(\.message).joined(separator: " ")
        case let .permissionRequired(streams): streams.map(Self.permissionMessage).joined(separator: "; ")
        case let .invalidPlan(message): message
        }
    }

    static func permissionMessage(_ stream: RecordStreamKind) -> String {
        stream == .screen ? "Screen Recording permission required" : "\(stream.sourceTitle) permission required"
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
/// into a resolved source set and canonical `RecordPlan` (Plan 118).
///
/// Every mode follows one rule. A source someone chose is used, or nothing records and the failure names it. None stays
/// none. Only a source nobody ever chose gets the default, and it is left out when there is none or it isn't allowed.
public enum QuickCaptureResolver {
    public static func resolve(
        mode: QuickCaptureMode,
        savedSettings: RecordPlanSettings,
        choices: CaptureChoices = CaptureChoices(),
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

        let targets = environment.screenTargets
        /// Sources that were chosen but aren't allowed, or aren't there. Either stops the recording.
        var blocked: [RecordStreamKind] = []
        var missing: [QuickCaptureGap] = []
        /// Sources nobody chose that are left out.
        var gaps: [QuickCaptureGap] = []
        var gapsNeedPermission = true

        func device(
            _ stream: RecordStreamKind, savedID: String?, in devices: [RecordCaptureDeviceDescriptor],
            status: RecordCaptureAuthorizationStatus
        ) -> RecordCaptureDeviceDescriptor? {
            guard !choices.declined.contains(stream) else { return nil }
            let connected = devices.filter { $0.kind == stream && $0.isConnected }
            guard let savedID = trimmedNonEmpty(savedID) else {
                guard mode != .last else { return nil }
                if isPermissionBlocked(status) {
                    gaps.append(QuickCaptureGap(stream: stream, message: QuickCaptureFailure.permissionMessage(stream)))
                    return nil
                }
                let standard = connected.first(where: \.isDefault) ?? connected.first
                if standard == nil, mode == .all {
                    gapsNeedPermission = false
                    gaps.append(QuickCaptureGap(stream: stream, message: "no \(stream.sourceTitle.lowercased()) found"))
                }
                return standard
            }
            if isPermissionBlocked(status) {
                blocked.append(stream)
                return nil
            }
            if let found = connected.first(where: { $0.id == savedID }) { return found }
            let name = choices.names[savedID] ?? devices.first(where: { $0.id == savedID })?.name
            missing.append(QuickCaptureGap(stream: stream, requestedID: savedID,
                                           message: MissingSourceText.message(stream, requestedID: savedID, name: name)))
            return nil
        }

        if mode == .last {
            guard trimmedNonEmpty(savedSettings.cameraDeviceID) != nil
                || trimmedNonEmpty(savedSettings.microphoneDeviceID) != nil || savedSettings.screen != nil else {
                return .failure(
                    .noSourcesAvailable("No previous capture sources saved. Choose sources in Record › Capture first.")
                )
            }
        }

        let resolvedCamera = mode == .last || mode == .all
            ? device(.camera, savedID: savedSettings.cameraDeviceID, in: environment.cameras,
                     status: environment.permissions.camera)
            : nil
        let resolvedMicrophone = device(.microphone, savedID: savedSettings.microphoneDeviceID,
                                        in: environment.microphones, status: environment.permissions.microphone)

        let screenStatus = environment.permissions.screen
        let mainDisplay = targets.displays.first(where: \.isMain) ?? targets.displays.first
        var resolvedScreen: ResolvedScreenMatch?
        switch mode {
        case .desktop:
            if let mainDisplay, !isPermissionBlocked(screenStatus) {
                resolvedScreen = ResolvedScreenMatch(display: mainDisplay)
            } else if isPermissionBlocked(screenStatus) || screenStatus == .notDetermined {
                blocked.append(.screen)
            } else {
                return .failure(.noSourcesAvailable("no display found"))
            }

        case .frontmostWindow:
            let window = if let requested = environment.frontmostWindowID {
                targets.window(withID: requested)
            } else {
                targets.windows.first(where: { $0.isOnScreen && $0.isActive })
                    ?? targets.windows.first(where: \.isOnScreen)
                    ?? targets.windows.first
            }
            if let window, !isPermissionBlocked(screenStatus) {
                resolvedScreen = ResolvedScreenMatch(
                    window: window, pixelSize: pixelSize(for: window, displays: targets.displays))
            } else if isPermissionBlocked(screenStatus) || (screenStatus == .notDetermined && targets.windows.isEmpty) {
                blocked.append(.screen)
            } else {
                return .failure(.noSourcesAvailable("no shareable window found"))
            }

        case .last, .all:
            if let choice = savedSettings.screen {
                resolvedScreen = isPermissionBlocked(screenStatus)
                    ? nil : resolveExistingScreen(choice: choice, choices: choices, targets: targets)
                if resolvedScreen == nil {
                    // Without the permission nothing is listed, so a missing window says nothing about the window.
                    if screenStatus == .authorized {
                        let id = screenChoiceID(choice)
                        missing.append(QuickCaptureGap(
                            stream: .screen, requestedID: id,
                            message: MissingSourceText.message(.screen, requestedID: id, name: choices.names[id])))
                    } else {
                        blocked.append(.screen)
                    }
                }
            } else if mode == .all {
                // "All sources" always includes a screen. Record starts with None there, so None isn't a refusal.
                if let mainDisplay, !isPermissionBlocked(screenStatus) {
                    resolvedScreen = ResolvedScreenMatch(display: mainDisplay)
                } else if screenStatus == .authorized {
                    gapsNeedPermission = false
                    gaps.append(QuickCaptureGap(stream: .screen, message: "no display found"))
                } else {
                    gaps.append(QuickCaptureGap(stream: .screen, message: QuickCaptureFailure.permissionMessage(.screen)))
                }
            }
        }

        // A permission comes first: until it is given, nothing else can be told for sure.
        if !blocked.isEmpty { return .failure(.permissionRequired(blocked)) }
        if !missing.isEmpty { return .failure(.sourceMissing(missing)) }
        guard resolvedCamera != nil || resolvedMicrophone != nil || resolvedScreen != nil else {
            return .failure(!gaps.isEmpty && gapsNeedPermission
                ? .permissionRequired(gaps.map(\.stream))
                : .noSourcesAvailable("no camera, screen or microphone available"))
        }

        resolvedSettings.cameraDeviceID = resolvedCamera?.id
        resolvedSettings.microphoneDeviceID = resolvedMicrophone?.id
        resolvedSettings.screen = resolvedScreen?.choice
        if resolvedScreen == nil { resolvedSettings.systemAudio = false }
        if resolvedMicrophone == nil { resolvedSettings.separateVoiceFile = false }

        let plan: RecordPlan
        do {
            plan = try withoutActuallyEscaping(fileExists) { escapingFileExists in
                try RecordPlanner.plan(
                    resolvedSettings,
                    camera: resolvedCamera,
                    screenPixelSize: resolvedScreen?.pixelSize,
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
            display: resolvedScreen?.display,
            window: resolvedScreen?.window,
            application: resolvedScreen?.application,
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
                screenDisplay: resolvedScreen?.display,
                screenWindow: resolvedScreen?.window,
                gaps: gaps,
                summary: summary
            )
        )
    }

    public static func availability(
        mode: QuickCaptureMode,
        savedSettings: RecordPlanSettings,
        choices: CaptureChoices = CaptureChoices(),
        environment: QuickCaptureEnvironment
    ) -> QuickCaptureAvailability {
        switch resolve(mode: mode, savedSettings: savedSettings, choices: choices, environment: environment) {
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

    private static func screenChoiceID(_ choice: RecordScreenChoice) -> String {
        switch choice {
        case let .display(id): "display:\(id)"
        case let .window(id): "window:\(id)"
        case let .application(bundleIdentifier, _): "application:\(bundleIdentifier)"
        }
    }

    private struct ResolvedScreenMatch {
        var choice: RecordScreenChoice
        var display: RecordScreenDisplayDescriptor?
        var window: RecordScreenWindowDescriptor?
        var application: RecordScreenApplicationDescriptor?
        var pixelSize: RecordScreenPixelSize?

        init(display: RecordScreenDisplayDescriptor) {
            choice = .display(id: UInt32(display.displayID))
            self.display = display
            pixelSize = display.nativePixelSize
        }

        init(window: RecordScreenWindowDescriptor, pixelSize: RecordScreenPixelSize?) {
            choice = .window(id: UInt32(window.windowID))
            self.window = window
            self.pixelSize = pixelSize
        }

        init(application: RecordScreenApplicationDescriptor, choice: RecordScreenChoice,
             display: RecordScreenDisplayDescriptor?) {
            self.choice = choice
            self.application = application
            self.display = display
            pixelSize = display?.nativePixelSize
        }
    }

    private static func resolveExistingScreen(
        choice: RecordScreenChoice,
        choices: CaptureChoices,
        targets: RecordScreenShareableTargets
    ) -> ResolvedScreenMatch? {
        switch choice {
        case let .display(id):
            return targets.display(withID: CGDirectDisplayID(id)).map(ResolvedScreenMatch.init(display:))
        case let .window(id):
            guard let found = ChosenWindow.find(CGWindowID(id), ownerBundleIdentifier: choices.windowOwner,
                                                title: choices.windowTitle, in: targets.windows),
                  let window = targets.window(withID: found) else { return nil }
            return ResolvedScreenMatch(window: window, pixelSize: pixelSize(for: window, displays: targets.displays))
        case let .application(bundleIdentifier, displayID):
            guard let app = targets.application(bundleIdentifier: bundleIdentifier) else { return nil }
            guard let displayID else {
                return ResolvedScreenMatch(application: app, choice: choice,
                                           display: targets.displays.first(where: \.isMain) ?? targets.displays.first)
            }
            // Someone chooses the app. Lutty picks the display it is on, so an unplugged one is picked again.
            let display = targets.display(withID: CGDirectDisplayID(displayID))
                ?? targets.preferredDisplayID(forApplication: bundleIdentifier)
                    .flatMap { targets.display(withID: CGDirectDisplayID($0)) }
            return ResolvedScreenMatch(
                application: app,
                choice: .application(bundleIdentifier: bundleIdentifier, displayID: display.map { UInt32($0.displayID) }),
                display: display)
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
