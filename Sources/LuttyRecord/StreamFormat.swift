import CoreGraphics
import Foundation
import ObjectiveC
import os
import LuttyCore
import LuttyFoundation
import LuttyComposite

// MARK: - Errors

/// Validation and runtime output routing errors for Lutty Stream (Plan 83).
public enum StreamFormatError: LocalizedError, Equatable, Sendable {
    case oddDimension(dimension: String, value: Int)
    case outOfRange(dimension: String, value: Int, min: Int, max: Int)
    case invalidSizeSpecification(String)
    case unsupportedFrameRate(Int)
    case unknownConnectApp(String)
    case virtualDisplayUnavailable
    case virtualDisplayCreationFailed(String)
    case noOutputAvailable

    public var errorDescription: String? {
        switch self {
        case let .oddDimension(dimension, value):
            "Stream \(dimension) must be an even integer (got \(value))."
        case let .outOfRange(dimension, value, min, max):
            "Stream \(dimension) must be between \(min) and \(max) pixels (got \(value))."
        case let .invalidSizeSpecification(raw):
            "Invalid stream size '\(raw)'. Expected a preset name (e.g. full-hd, hd, qhd, 4k, vertical, square) or WxH dimensions."
        case let .unsupportedFrameRate(value):
            "Unsupported stream frame rate '\(value) fps'. Supported values are 30 and 60 fps."
        case let .unknownConnectApp(raw):
            "Unknown meeting app '\(raw)'. Expected one of: zoom, teams, meet, slack, other."
        case .virtualDisplayUnavailable:
            "Lutty can’t add its own display on this Mac."
        case let .virtualDisplayCreationFailed(reason):
            "Failed to create Lutty virtual display: \(reason)"
        case .noOutputAvailable:
            "No eligible Stream output display is available."
        }
    }
}

// MARK: - Display Presets & Sizes

/// Standard Stream virtual-display size presets defined in Plan 83.
public enum StreamDisplayPreset: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case fullHD = "full-hd"
    case hd = "hd"
    case qhd = "qhd"
    case uhd4K = "4k"
    case vertical = "vertical"
    case square = "square"
    case custom = "custom"

    public static let defaultPreset: StreamDisplayPreset = .fullHD

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fullHD: "Full HD"
        case .hd: "HD"
        case .qhd: "QHD"
        case .uhd4K: "4K"
        case .vertical: "Vertical"
        case .square: "Square"
        case .custom: "Custom"
        }
    }

    public var fixedSize: StreamDisplaySize? {
        switch self {
        case .fullHD: .fullHD
        case .hd: .hd
        case .qhd: .qhd
        case .uhd4K: .uhd4K
        case .vertical: .vertical
        case .square: .square
        case .custom: nil
        }
    }

    public var isDefault: Bool {
        self == .fullHD
    }

    public var aspect: String {
        switch self {
        case .fullHD, .hd, .qhd, .uhd4K: "16:9"
        case .vertical: "9:16"
        case .square: "1:1"
        case .custom: "Custom"
        }
    }

    public var summary: String {
        switch self {
        case .fullHD: "Most calls and recordings"
        case .hd: "Slow connections, older Macs"
        case .qhd: "Detailed screen content"
        case .uhd4K: "Local recording of the call; few apps send this much"
        case .vertical: "Portrait viewers"
        case .square: "Square social / side-by-side frame"
        case .custom: "Any even width and height"
        }
    }

    public static func parse(_ raw: String) -> StreamDisplayPreset? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        switch normalized {
        case "full-hd", "fullhd", "full hd", "1080p":
            return .fullHD
        case "hd", "720p":
            return .hd
        case "qhd", "1440p":
            return .qhd
        case "4k", "2160p", "uhd", "uhd-4k", "uhd4k":
            return .uhd4K
        case "vertical", "portrait", "9:16":
            return .vertical
        case "square", "1:1":
            return .square
        case "custom":
            return .custom
        default:
            return nil
        }
    }
}

/// Validated even pixel dimensions for a Stream virtual display or output window.
public struct StreamDisplaySize: Codable, Equatable, Hashable, Sendable {
    public static let minDimension = 320
    public static let maxDimension = 7680

    public static let fullHD = StreamDisplaySize(uncheckedWidth: 1920, height: 1080)
    public static let hd = StreamDisplaySize(uncheckedWidth: 1280, height: 720)
    public static let qhd = StreamDisplaySize(uncheckedWidth: 2560, height: 1440)
    public static let uhd4K = StreamDisplaySize(uncheckedWidth: 3840, height: 2160)
    public static let vertical = StreamDisplaySize(uncheckedWidth: 1080, height: 1920)
    public static let square = StreamDisplaySize(uncheckedWidth: 1080, height: 1080)

    public let width: Int
    public let height: Int

    private enum CodingKeys: String, CodingKey {
        case width
        case height
    }

    internal init(uncheckedWidth width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public init(width: Int, height: Int) throws {
        let validated = try Self.validated(width: width, height: height)
        self.width = validated.width
        self.height = validated.height
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let width = try container.decode(Int.self, forKey: .width)
        let height = try container.decode(Int.self, forKey: .height)
        let validated = try Self.validated(width: width, height: height)
        self.width = validated.width
        self.height = validated.height
    }

    public static func validated(width: Int, height: Int) throws -> StreamDisplaySize {
        guard (minDimension...maxDimension).contains(width) else {
            throw StreamFormatError.outOfRange(
                dimension: "width",
                value: width,
                min: minDimension,
                max: maxDimension
            )
        }
        guard (minDimension...maxDimension).contains(height) else {
            throw StreamFormatError.outOfRange(
                dimension: "height",
                value: height,
                min: minDimension,
                max: maxDimension
            )
        }
        guard width.isMultiple(of: 2) else {
            throw StreamFormatError.oddDimension(dimension: "width", value: width)
        }
        guard height.isMultiple(of: 2) else {
            throw StreamFormatError.oddDimension(dimension: "height", value: height)
        }
        return StreamDisplaySize(uncheckedWidth: width, height: height)
    }

    /// Clamps and rounds arbitrary pixel dimensions (such as a physical display mode) to valid even stream dimensions.
    public static func clampedEven(width: Int, height: Int) -> StreamDisplaySize {
        func clampAxis(_ value: Int) -> Int {
            let clamped = min(maxDimension, max(minDimension, value))
            return clamped.isMultiple(of: 2) ? clamped : max(minDimension, clamped - 1)
        }
        return StreamDisplaySize(uncheckedWidth: clampAxis(width), height: clampAxis(height))
    }

    public static func parse(_ raw: String) throws -> StreamDisplaySize {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StreamFormatError.invalidSizeSpecification(raw)
        }
        if let preset = StreamDisplayPreset.parse(trimmed) {
            if let fixedSize = preset.fixedSize {
                return fixedSize
            }
            throw StreamFormatError.invalidSizeSpecification(raw)
        }

        let normalized = trimmed
            .replacingOccurrences(of: "×", with: "x")
            .replacingOccurrences(of: "X", with: "x")
        let parts = normalized.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let width = Int(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let height = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw StreamFormatError.invalidSizeSpecification(raw)
        }
        return try validated(width: width, height: height)
    }

    public var matchedPreset: StreamDisplayPreset {
        switch self {
        case .fullHD: .fullHD
        case .hd: .hd
        case .qhd: .qhd
        case .uhd4K: .uhd4K
        case .vertical: .vertical
        case .square: .square
        default: .custom
        }
    }

    public var formatted: String {
        "\(width)×\(height)"
    }

    public var cliToken: String {
        "\(width)x\(height)"
    }

    public var cgSize: CGSize {
        CGSize(width: width, height: height)
    }

    public var aspectRatio: Double {
        Double(width) / Double(height)
    }
}

// MARK: - Frame Rate

/// Supported Stream output frame rates.
public enum StreamFrameRate: Int, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case fps30 = 30
    case fps60 = 60

    public static let defaultRate: StreamFrameRate = .fps30

    public var id: Int { rawValue }

    public var title: String {
        "\(rawValue) fps"
    }

    public var frameIntervalSeconds: Double {
        1.0 / Double(rawValue)
    }

    public static func validated(_ value: Int) throws -> StreamFrameRate {
        guard let rate = StreamFrameRate(rawValue: value) else {
            throw StreamFormatError.unsupportedFrameRate(value)
        }
        return rate
    }
}

// MARK: - Connect Guide

/// Meeting / streaming app selector for Plan 83's Connect guide.
public enum StreamConnectApp: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case zoom
    case teams
    case meet
    case slack
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .zoom: "Zoom"
        case .teams: "Microsoft Teams"
        case .meet: "Google Meet"
        case .slack: "Slack huddles"
        case .other: "Other"
        }
    }

    public var shortTitle: String {
        switch self {
        case .zoom: "Zoom"
        case .teams: "Teams"
        case .meet: "Google Meet"
        case .slack: "Slack"
        case .other: "Other"
        }
    }

    public var cliID: String { rawValue }

    public static func parse(_ raw: String) -> StreamConnectApp? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        switch normalized {
        case "zoom":
            return .zoom
        case "teams", "microsoft-teams", "microsoft teams", "ms-teams", "msteams":
            return .teams
        case "meet", "google-meet", "google meet":
            return .meet
        case "slack", "slack-huddles", "slack huddles":
            return .slack
        case "other":
            return .other
        default:
            return nil
        }
    }

    public static func validated(_ raw: String) throws -> StreamConnectApp {
        guard let app = parse(raw) else {
            throw StreamFormatError.unknownConnectApp(raw)
        }
        return app
    }
}

/// Step-by-step connection guidance for sharing Lutty Stream into a meeting app.
public struct StreamConnectGuide: Codable, Equatable, Hashable, Sendable {
    public let app: StreamConnectApp
    public let title: String
    public let shareTargetName: String
    public let steps: [String]
    public let audioNote: String
    public let cameraTip: String
    public let notes: [String]

    public init(
        app: StreamConnectApp,
        title: String,
        shareTargetName: String,
        steps: [String],
        audioNote: String,
        cameraTip: String,
        notes: [String]
    ) {
        self.app = app
        self.title = title
        self.shareTargetName = shareTargetName
        self.steps = steps
        self.audioNote = audioNote
        self.cameraTip = cameraTip
        self.notes = notes
    }

    public static let sharedAudioNote =
        "Lutty plays composition audio (content videos and music) through normal macOS output. Your voice goes directly through the meeting app's own microphone setting and is never routed through Lutty's speakers."

    public static let sharedCameraTip =
        "If you appear inside Lutty's composition, turn off your camera inside the meeting app so you do not appear twice."

    public static func guide(
        for app: StreamConnectApp,
        shareTargetName: String = StreamFormatConfiguration.defaultDisplayName
    ) -> StreamConnectGuide {
        let trimmedTarget = shareTargetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmedTarget.isEmpty ? StreamFormatConfiguration.defaultDisplayName : trimmedTarget

        let steps: [String]
        let notes: [String]
        switch app {
        case .zoom:
            steps = [
                "In Zoom, open Share and select \"\(target)\".",
                "Leave \"Optimize for video clip\" off when sharing code or a screen — turn it on only for a full-screen video clip.",
                "Tick \"Share sound\" if your composition includes content with audio."
            ]
            notes = [
                "Leave \"Optimize for video clip\" off when sharing code or a screen (it can blur small text); turn it on only for a full-screen video clip."
            ]
        case .teams:
            steps = [
                "In Microsoft Teams, choose Share › Screen › \"\(target)\".",
                "Turn on \"Include sound\" if your composition includes content with audio."
            ]
            notes = [
                "On Mac, \"Include sound\" requires the Microsoft Teams audio driver."
            ]
        case .meet:
            steps = [
                "In Google Meet, choose Present › Your entire screen › \"\(target)\".",
                "Tick \"Also share system audio\" if your composition includes content with audio."
            ]
            notes = [
                "Your browser needs Screen Recording permission in macOS System Settings › Privacy & Security › Screen & System Audio Recording."
            ]
        case .slack:
            steps = [
                "In Slack huddles, choose Share screen › \"\(target)\".",
                "Click \"Share system audio\" if your composition includes content with audio."
            ]
            notes = [
                "Slack needs Screen Recording permission in macOS System Settings to list \"\(target)\"."
            ]
        case .other:
            steps = [
                "In your app, choose Share screen or Share window › \"\(target)\" (or the \"\(StreamFormatConfiguration.defaultWindowTitle)\" window in Output Window fallback mode).",
                "Enable the app's system-audio share toggle when playing content clips with sound."
            ]
            notes = [
                "Any meeting, streaming, or recording app that shares a macOS display or window works with Lutty Stream."
            ]
        }

        return StreamConnectGuide(
            app: app,
            title: app.title,
            shareTargetName: target,
            steps: steps,
            audioNote: sharedAudioNote,
            cameraTip: sharedCameraTip,
            notes: notes
        )
    }
}

// MARK: - Output Routing & Configuration

/// User preference for where Lutty Stream sends its composed output.
public enum StreamOutputModePreference: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case automatic = "automatic"
    case virtualDisplay = "virtual-display"
    case realDisplay = "real-display"
    case outputWindow = "output-window"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic (Virtual Display)"
        case .virtualDisplay: "Virtual Display"
        case .realDisplay: "Secondary Display"
        case .outputWindow: "Output Window"
        }
    }

    public static func parse(_ raw: String) -> StreamOutputModePreference? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        return StreamOutputModePreference(rawValue: normalized)
    }
}

/// Snapshot metadata for a physical or virtual macOS display target.
public struct StreamDisplayTargetInfo: Codable, Equatable, Hashable, Sendable {
    public let displayID: CGDirectDisplayID
    public let name: String
    public let widthPixels: Int
    public let heightPixels: Int
    public let pointPixelScale: Double
    public let refreshRateHz: Double
    public let isMain: Bool
    public let isVirtual: Bool

    public init(
        displayID: CGDirectDisplayID,
        name: String,
        widthPixels: Int,
        heightPixels: Int,
        pointPixelScale: Double = 1.0,
        refreshRateHz: Double = 30.0,
        isMain: Bool = false,
        isVirtual: Bool = false
    ) {
        self.displayID = displayID
        self.name = name
        self.widthPixels = widthPixels
        self.heightPixels = heightPixels
        self.pointPixelScale = pointPixelScale
        self.refreshRateHz = refreshRateHz
        self.isMain = isMain
        self.isVirtual = isVirtual
    }

    public var resolvedStreamSize: StreamDisplaySize {
        if let valid = try? StreamDisplaySize.validated(width: widthPixels, height: heightPixels) {
            return valid
        }
        return StreamDisplaySize.clampedEven(width: widthPixels, height: heightPixels)
    }
}

/// Active Stream output destination resolved by `StreamOutputRouter`.
public enum StreamOutputRoute: Codable, Equatable, Hashable, Sendable {
    case virtualDisplay(displayID: CGDirectDisplayID, name: String, size: StreamDisplaySize, frameRate: StreamFrameRate)
    case realDisplay(displayID: CGDirectDisplayID, name: String, actualSize: StreamDisplaySize)
    case outputWindow(size: StreamDisplaySize)

    public var kind: String {
        switch self {
        case .virtualDisplay: "virtual-display"
        case .realDisplay: "real-display"
        case .outputWindow: "output-window"
        }
    }

    public var displayID: CGDirectDisplayID? {
        switch self {
        case let .virtualDisplay(displayID, _, _, _): displayID
        case let .realDisplay(displayID, _, _): displayID
        case .outputWindow: nil
        }
    }

    public var outputSize: StreamDisplaySize {
        switch self {
        case let .virtualDisplay(_, _, size, _): size
        case let .realDisplay(_, _, actualSize): actualSize
        case let .outputWindow(size): size
        }
    }

    public var summary: String {
        switch self {
        case let .virtualDisplay(_, name, size, frameRate):
            "\(name) (\(size.formatted), \(frameRate.title))"
        case let .realDisplay(_, name, actualSize):
            "\(name) (\(actualSize.formatted))"
        case let .outputWindow(size):
            "\(StreamFormatConfiguration.defaultWindowTitle) (\(size.formatted))"
        }
    }
}

/// Complete Stream output configuration (Plan 83).
public struct StreamFormatConfiguration: Codable, Equatable, Hashable, Sendable {
    public static let defaultDisplayName = "Lutty Stream"
    public static let defaultWindowTitle = "Lutty Output"

    public var size: StreamDisplaySize
    public var frameRate: StreamFrameRate
    public var outputModePreference: StreamOutputModePreference
    public var preferredRealDisplayID: CGDirectDisplayID?
    public var showSafeArea: Bool
    public var pointerGuardEnabled: Bool
    public var recordToo: Bool
    public var connectApp: StreamConnectApp

    public init(
        size: StreamDisplaySize = .fullHD,
        frameRate: StreamFrameRate = .fps30,
        outputModePreference: StreamOutputModePreference = .automatic,
        preferredRealDisplayID: CGDirectDisplayID? = nil,
        showSafeArea: Bool = false,
        pointerGuardEnabled: Bool = true,
        recordToo: Bool = false,
        connectApp: StreamConnectApp = .zoom
    ) {
        self.size = size
        self.frameRate = frameRate
        self.outputModePreference = outputModePreference
        self.preferredRealDisplayID = preferredRealDisplayID
        self.showSafeArea = showSafeArea
        self.pointerGuardEnabled = pointerGuardEnabled
        self.recordToo = recordToo
        self.connectApp = connectApp
    }
}

// MARK: - Virtual Display Self-Capture Exclusion Registry

/// Process-wide thread-safe registry of Lutty's active virtual Stream display IDs.
///
/// ScreenCaptureKit discovery and display filter resolution automatically consult this registry
/// so Lutty's own Stream virtual display never appears as a capturable screen source (preventing
/// hall-of-mirrors feedback loops).
public enum StreamVirtualDisplayExclusion {
    private static let activeIDsLock = OSAllocatedUnfairLock<Set<CGDirectDisplayID>>(initialState: [])

    public static func register(_ displayID: CGDirectDisplayID) {
        guard displayID != 0 else { return }
        activeIDsLock.withLock { _ = $0.insert(displayID) }
    }

    public static func unregister(_ displayID: CGDirectDisplayID) {
        activeIDsLock.withLock { _ = $0.remove(displayID) }
    }

    public static func clear() {
        activeIDsLock.withLock { $0.removeAll() }
    }

    public static var activeDisplayIDs: Set<CGDirectDisplayID> {
        activeIDsLock.withLock { $0 }
    }

    public static func isExcluded(_ displayID: CGDirectDisplayID) -> Bool {
        activeIDsLock.withLock { $0.contains(displayID) }
    }

    public static func filter(_ displays: [RecordScreenDisplayDescriptor]) -> [RecordScreenDisplayDescriptor] {
        let excluded = activeDisplayIDs
        guard !excluded.isEmpty else { return displays }
        return displays.filter { !excluded.contains($0.displayID) }
    }
}

// MARK: - Display Provider & Output Router

/// Platform boundary for creating/destroying Lutty's virtual display, listing real displays,
/// and presenting the borderless/fallback Stream output window.
public protocol StreamDisplayProvider: Sendable {
    var isVirtualDisplaySupported: Bool { get }
    func createVirtualDisplay(
        name: String,
        size: StreamDisplaySize,
        frameRate: StreamFrameRate
    ) throws -> StreamDisplayTargetInfo
    func destroyVirtualDisplay(displayID: CGDirectDisplayID)
    func availableRealDisplays(excluding excludedDisplayIDs: Set<CGDirectDisplayID>) -> [StreamDisplayTargetInfo]
    func openOutputWindow(on target: StreamOutputRoute) throws
    func closeOutputWindow()
}

/// Deterministic Plan 83 output router implementing the fallback chain
/// (`virtualDisplay` → secondary `realDisplay` → `outputWindow`) and atomic recreate-on-size-change.
public struct StreamOutputRouter: Sendable {
    public init() {}

    public func startOutput(
        configuration: StreamFormatConfiguration,
        provider: any StreamDisplayProvider
    ) throws -> (route: StreamOutputRoute, fallbackNotice: String?) {
        switch configuration.outputModePreference {
        case .automatic:
            return try startAutomaticOutput(configuration: configuration, provider: provider)

        case .virtualDisplay:
            guard provider.isVirtualDisplaySupported else {
                throw StreamFormatError.virtualDisplayUnavailable
            }
            let route = try createAndOpenVirtualDisplay(configuration: configuration, provider: provider)
            return (route, nil)

        case .realDisplay:
            guard let display = selectSecondaryRealDisplay(
                preferredDisplayID: configuration.preferredRealDisplayID,
                provider: provider
            ) else {
                throw StreamFormatError.noOutputAvailable
            }
            let route = StreamOutputRoute.realDisplay(
                displayID: display.displayID,
                name: display.name,
                actualSize: display.resolvedStreamSize
            )
            try provider.openOutputWindow(on: route)
            return (route, nil)

        case .outputWindow:
            let route = StreamOutputRoute.outputWindow(size: configuration.size)
            try provider.openOutputWindow(on: route)
            return (route, nil)
        }
    }

    public func stopOutput(
        route: StreamOutputRoute?,
        provider: any StreamDisplayProvider
    ) {
        provider.closeOutputWindow()
        if case let .virtualDisplay(displayID, _, _, _) = route {
            StreamVirtualDisplayExclusion.unregister(displayID)
            provider.destroyVirtualDisplay(displayID: displayID)
        }
    }

    /// Destroys any existing virtual display and closes the output window completely BEFORE
    /// allocating a replacement display for the updated size/frame rate (required by macOS
    /// virtual display mode immutability).
    public func recreateForSizeChange(
        currentRoute: StreamOutputRoute?,
        updatedConfiguration: StreamFormatConfiguration,
        provider: any StreamDisplayProvider
    ) throws -> (route: StreamOutputRoute, fallbackNotice: String?) {
        stopOutput(route: currentRoute, provider: provider)
        return try startOutput(configuration: updatedConfiguration, provider: provider)
    }

    // MARK: - Private Routing Helpers

    private func startAutomaticOutput(
        configuration: StreamFormatConfiguration,
        provider: any StreamDisplayProvider
    ) throws -> (route: StreamOutputRoute, fallbackNotice: String?) {
        var virtualDisplayFailureDetail: String?

        if provider.isVirtualDisplaySupported {
            do {
                let route = try createAndOpenVirtualDisplay(configuration: configuration, provider: provider)
                return (route, nil)
            } catch {
                virtualDisplayFailureDetail = error.localizedDescription
            }
        } else {
            virtualDisplayFailureDetail = StreamFormatError.virtualDisplayUnavailable.localizedDescription
        }

        let reasonPrefix = virtualDisplayFailureDetail ?? "Virtual display is unavailable."

        if let secondary = selectSecondaryRealDisplay(
            preferredDisplayID: configuration.preferredRealDisplayID,
            provider: provider
        ) {
            let route = StreamOutputRoute.realDisplay(
                displayID: secondary.displayID,
                name: secondary.name,
                actualSize: secondary.resolvedStreamSize
            )
            try provider.openOutputWindow(on: route)
            let notice = "\(reasonPrefix) Falling back to secondary display \"\(secondary.name)\" (\(route.outputSize.formatted)); Output Window mode is also available."
            return (route, notice)
        }

        let fallbackRoute = StreamOutputRoute.outputWindow(size: configuration.size)
        try provider.openOutputWindow(on: fallbackRoute)
        let notice = "\(reasonPrefix) No secondary display is connected, so Lutty opened the \"\(StreamFormatConfiguration.defaultWindowTitle)\" window (\(configuration.size.formatted))."
        return (fallbackRoute, notice)
    }

    private func createAndOpenVirtualDisplay(
        configuration: StreamFormatConfiguration,
        provider: any StreamDisplayProvider
    ) throws -> StreamOutputRoute {
        let info = try provider.createVirtualDisplay(
            name: StreamFormatConfiguration.defaultDisplayName,
            size: configuration.size,
            frameRate: configuration.frameRate
        )
        StreamVirtualDisplayExclusion.register(info.displayID)
        let route = StreamOutputRoute.virtualDisplay(
            displayID: info.displayID,
            name: info.name,
            size: configuration.size,
            frameRate: configuration.frameRate
        )
        do {
            try provider.openOutputWindow(on: route)
            return route
        } catch {
            StreamVirtualDisplayExclusion.unregister(info.displayID)
            provider.destroyVirtualDisplay(displayID: info.displayID)
            throw error
        }
    }

    private func selectSecondaryRealDisplay(
        preferredDisplayID: CGDirectDisplayID?,
        provider: any StreamDisplayProvider
    ) -> StreamDisplayTargetInfo? {
        let excluded = StreamVirtualDisplayExclusion.activeDisplayIDs
        let candidates = provider
            .availableRealDisplays(excluding: excluded)
            .filter { !$0.isMain && !$0.isVirtual && !excluded.contains($0.displayID) }
        if let preferredDisplayID,
           let preferred = candidates.first(where: { $0.displayID == preferredDisplayID }) {
            return preferred
        }
        return candidates.first
    }
}

// MARK: - Display Placement & Geometry Helpers

/// Pure geometry helpers for placing Lutty's virtual display off the corner of all real displays,
/// clamping stray pointers back onto the nearest real display, and converting CoreGraphics bounds to Cocoa coordinates.
public enum StreamDisplayPlacement {
    /// Computes an integer display origin just outside the bottom-right corner of the union of all non-empty real displays.
    public static func offCornerOrigin(forRealDisplayBounds boundsList: [CGRect]) -> CGPoint {
        let valid = boundsList.filter { !$0.isEmpty && $0.width > 0 && $0.height > 0 }
        guard let first = valid.first else { return .zero }
        let union = valid.dropFirst().reduce(first) { $0.union($1) }
        return CGPoint(x: Int(union.maxX.rounded()), y: Int(union.maxY.rounded()))
    }

    /// Returns a clamped pointer destination on the nearest non-empty real display when `location` lies inside `virtualBounds`.
    public static func clampedPointerLocation(
        _ location: CGPoint,
        virtualBounds: CGRect,
        realDisplayBounds: [CGRect]
    ) -> CGPoint? {
        guard !virtualBounds.isEmpty, virtualBounds.contains(location) else { return nil }
        let validReal = realDisplayBounds.filter { !$0.isEmpty && $0.width > 0 && $0.height > 0 }
        guard !validReal.isEmpty else { return nil }

        var bestPoint: CGPoint?
        var bestDistanceSquared = Double.infinity

        for bounds in validReal {
            let insetBounds = (bounds.width > 8 && bounds.height > 8)
                ? bounds.insetBy(dx: 2, dy: 2)
                : bounds
            let clampedX = min(max(location.x, insetBounds.minX), insetBounds.maxX)
            let clampedY = min(max(location.y, insetBounds.minY), insetBounds.maxY)
            let dx = Double(location.x - clampedX)
            let dy = Double(location.y - clampedY)
            let distSq = dx * dx + dy * dy
            if distSq < bestDistanceSquared {
                bestDistanceSquared = distSq
                bestPoint = CGPoint(x: clampedX, y: clampedY)
            }
        }
        return bestPoint
    }

    /// Converts top-left CoreGraphics display bounds into bottom-left Cocoa screen coordinates.
    /// Returns `nil` when `cgBounds` is empty or `primaryDisplayHeight <= 0`.
    public static func cocoaFrame(
        fromCGDisplayBounds cgBounds: CGRect,
        primaryDisplayHeight: CGFloat
    ) -> NSRect? {
        guard !cgBounds.isEmpty,
              cgBounds.width > 0,
              cgBounds.height > 0,
              primaryDisplayHeight.isFinite,
              primaryDisplayHeight > 0 else {
            return nil
        }
        let cocoaY = primaryDisplayHeight - cgBounds.origin.y - cgBounds.size.height
        return NSRect(
            x: cgBounds.origin.x,
            y: cocoaY,
            width: cgBounds.size.width,
            height: cgBounds.size.height
        )
    }
}

// MARK: - System Virtual Display Probe

/// Read-only runtime capability and online display status snapshot for Stream.
public struct StreamSystemStatus: Codable, Equatable, Sendable {
    public let virtualDisplayRuntimeAvailable: Bool
    public let activeVirtualDisplayIDs: [CGDirectDisplayID]
    public let displays: [StreamDisplayTargetInfo]
    public let fallbackOrder: [String]

    public init(
        virtualDisplayRuntimeAvailable: Bool,
        activeVirtualDisplayIDs: [CGDirectDisplayID],
        displays: [StreamDisplayTargetInfo],
        fallbackOrder: [String]
    ) {
        self.virtualDisplayRuntimeAvailable = virtualDisplayRuntimeAvailable
        self.activeVirtualDisplayIDs = activeVirtualDisplayIDs
        self.displays = displays
        self.fallbackOrder = fallbackOrder
    }
}

/// Pure-Swift runtime probe for `CGVirtualDisplay` availability and online CoreGraphics displays.
public enum StreamVirtualDisplayProbe {
    /// Vendor identifier ("LT") assigned to Lutty-created virtual displays.
    public static let virtualDisplayVendorID: UInt32 = 0x4C54

    /// Encodes output dimensions and frame rate into a deterministic virtual-display serial number so
    /// macOS WindowServer does not restore a cached mode from a previous size on re-creation.
    public static func virtualDisplaySerialNumber(
        for size: StreamDisplaySize,
        frameRate: StreamFrameRate
    ) -> UInt32 {
        let rateBits: UInt32 = frameRate == .fps60 ? 2 : 1
        return (UInt32(truncatingIfNeeded: size.width) << 16)
            | (UInt32(truncatingIfNeeded: size.height) << 2)
            | rateBits
    }

    public static let fallbackOrder: [String] = [
        "virtual-display",
        "real-display",
        "output-window"
    ]

    public static var isVirtualDisplayRuntimeAvailable: Bool {
        guard let displayClass = NSClassFromString("CGVirtualDisplay"),
              let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor"),
              let settingsClass = NSClassFromString("CGVirtualDisplaySettings"),
              let modeClass = NSClassFromString("CGVirtualDisplayMode") else {
            return false
        }

        let allocSel = NSSelectorFromString("alloc")
        let descriptorInstanceSelectors = [
            "init",
            "setName:",
            "setMaxPixelsWide:",
            "setMaxPixelsHigh:",
            "setSizeInMillimeters:",
            "setVendorID:",
            "setProductID:",
            "setSerialNum:",
            "setQueue:",
            "setTerminationHandler:",
        ]
        let modeInstanceSelectors = [
            "initWithWidth:height:refreshRate:",
        ]
        let settingsInstanceSelectors = [
            "init",
            "setHiDPI:",
            "setModes:",
        ]
        let displayInstanceSelectors = [
            "initWithDescriptor:",
            "applySettings:",
            "displayID",
        ]

        guard class_getClassMethod(descriptorClass, allocSel) != nil,
              class_getClassMethod(modeClass, allocSel) != nil,
              class_getClassMethod(settingsClass, allocSel) != nil,
              class_getClassMethod(displayClass, allocSel) != nil else {
            return false
        }
        guard descriptorInstanceSelectors.allSatisfy({ class_getInstanceMethod(descriptorClass, NSSelectorFromString($0)) != nil }),
              modeInstanceSelectors.allSatisfy({ class_getInstanceMethod(modeClass, NSSelectorFromString($0)) != nil }),
              settingsInstanceSelectors.allSatisfy({ class_getInstanceMethod(settingsClass, NSSelectorFromString($0)) != nil }),
              displayInstanceSelectors.allSatisfy({ class_getInstanceMethod(displayClass, NSSelectorFromString($0)) != nil }) else {
            return false
        }
        return true
    }

    /// Aggregates in-process registered virtual display IDs with any online virtual displays reported by CoreGraphics
    /// (including virtual displays owned by a sibling `Lutty.app` process).
    public static func aggregatedVirtualDisplayIDs(
        registered: Set<CGDirectDisplayID>,
        displays: [StreamDisplayTargetInfo]
    ) -> [CGDirectDisplayID] {
        registered.union(displays.filter(\.isVirtual).map(\.displayID)).sorted()
    }

    public static func currentStatus(
        extraVirtualDisplayIDs: Set<CGDirectDisplayID> = []
    ) -> StreamSystemStatus {
        let activeVirtualIDs = StreamVirtualDisplayExclusion.activeDisplayIDs.union(extraVirtualDisplayIDs)
        let mainDisplayID = CGMainDisplayID()

        var displayCount: UInt32 = 0
        var displayIDs: [CGDirectDisplayID] = []
        if CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 {
            var buffer = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            var retrievedCount: UInt32 = 0
            if CGGetOnlineDisplayList(displayCount, &buffer, &retrievedCount) == .success {
                displayIDs = Array(buffer.prefix(Int(retrievedCount)))
            }
        }

        let displays: [StreamDisplayTargetInfo] = displayIDs.map { displayID in
            let mode = CGDisplayCopyDisplayMode(displayID)
            let bounds = CGDisplayBounds(displayID)
            let pixelWidth = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(displayID))
            let pixelHeight = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(displayID))
            let pointWidth = mode?.width ?? max(1, Int(bounds.width.rounded()))
            let scale = pointWidth > 0
                ? max(1.0, Double(pixelWidth) / Double(pointWidth))
                : 1.0
            let refreshRate = mode?.refreshRate ?? 0.0
            let isMain = displayID == mainDisplayID
            let isVirtual = activeVirtualIDs.contains(displayID)
                || CGDisplayVendorNumber(displayID) == virtualDisplayVendorID
            let name: String
            if isVirtual {
                name = StreamFormatConfiguration.defaultDisplayName
            } else if isMain {
                name = "Main Display (\(displayID))"
            } else {
                name = "Display \(displayID)"
            }
            return StreamDisplayTargetInfo(
                displayID: displayID,
                name: name,
                widthPixels: pixelWidth,
                heightPixels: pixelHeight,
                pointPixelScale: scale,
                refreshRateHz: refreshRate,
                isMain: isMain,
                isVirtual: isVirtual
            )
        }

        let allVirtualIDs = aggregatedVirtualDisplayIDs(registered: activeVirtualIDs, displays: displays)
        return StreamSystemStatus(
            virtualDisplayRuntimeAvailable: isVirtualDisplayRuntimeAvailable,
            activeVirtualDisplayIDs: allVirtualIDs,
            displays: displays,
            fallbackOrder: fallbackOrder
        )
    }
}

// MARK: - Frame Delivery Hub

/// Thread-safe source-frame store and single-pass composed-frame fanout hub for Stream.
///
/// Late or paused sources retain their last stored frame in `currentSourceFrames()`, while
/// each `publishComposedFrame(_:)` call increments a monotonic sequence counter and invokes
/// every registered output handler once outside the internal lock.
public final class StreamFrameDeliveryHub<Frame: Sendable>: Sendable {
    private struct OutputRegistration: Sendable {
        let id: String
        let handler: @Sendable (UInt64, Frame) -> Void
    }

    private struct State: Sendable {
        var sourceFrames: [CompositeSlotRole: Frame] = [:]
        var outputs: [OutputRegistration] = []
        var sequence: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    public init() {}

    public func updateSourceFrame(_ frame: Frame, for role: CompositeSlotRole) {
        state.withLock { $0.sourceFrames[role] = frame }
    }

    public func clearSourceFrame(for role: CompositeSlotRole) {
        state.withLock { _ = $0.sourceFrames.removeValue(forKey: role) }
    }

    public func clearAllSources() {
        state.withLock { $0.sourceFrames.removeAll() }
    }

    public func currentSourceFrames() -> [CompositeSlotRole: Frame] {
        state.withLock { $0.sourceFrames }
    }

    public func sourceFrame(for role: CompositeSlotRole) -> Frame? {
        state.withLock { $0.sourceFrames[role] }
    }

    public func registerOutput(
        id: String,
        handler: @escaping @Sendable (UInt64, Frame) -> Void
    ) {
        state.withLock { state in
            if let existingIndex = state.outputs.firstIndex(where: { $0.id == id }) {
                state.outputs[existingIndex] = OutputRegistration(id: id, handler: handler)
            } else {
                state.outputs.append(OutputRegistration(id: id, handler: handler))
            }
        }
    }

    public func unregisterOutput(id: String) {
        state.withLock { state in
            state.outputs.removeAll { $0.id == id }
        }
    }

    public var registeredOutputIDs: [String] {
        state.withLock { $0.outputs.map(\.id) }
    }

    public var publishedFrameCount: UInt64 {
        state.withLock { $0.sequence }
    }

    @discardableResult
    public func publishComposedFrame(_ frame: Frame) -> UInt64 {
        let (sequence, handlers): (UInt64, [@Sendable (UInt64, Frame) -> Void]) = state.withLock { state in
            state.sequence &+= 1
            return (state.sequence, state.outputs.map(\.handler))
        }
        for handler in handlers {
            handler(sequence, frame)
        }
        return sequence
    }
}
