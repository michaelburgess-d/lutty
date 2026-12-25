import CoreGraphics
import Foundation
import LuttyCore

/// Finds the window someone chose, even after its app or the Mac has restarted.
public enum ChosenWindow {
    /// macOS gives a window a new number each time it opens and can reuse an old one, so the number alone could point at
    /// another app's window. The number counts only for the same app. Without it, one window of that app with the same
    /// title is the same window; two could be either, so neither is.
    ///
    /// - Parameter ownerBundleIdentifier: `nil` when it wasn't noted, so only the number is known.
    public static func find(
        _ windowID: CGWindowID,
        ownerBundleIdentifier: String?,
        title: String?,
        in windows: [RecordScreenWindowDescriptor]
    ) -> CGWindowID? {
        if let window = windows.first(where: { $0.windowID == windowID }),
           ownerBundleIdentifier == nil || window.ownerBundleIdentifier == ownerBundleIdentifier {
            return windowID
        }
        guard let ownerBundleIdentifier, let title, !title.isEmpty else { return nil }
        let same = windows.filter { $0.ownerBundleIdentifier == ownerBundleIdentifier && $0.title == title }
        return same.count == 1 ? same[0].windowID : nil
    }
}

/// A screen, window or app someone chose, kept for the Recent list and to find and name it later.
public struct RecordRecentScreenTarget: Codable, Equatable, Identifiable, Sendable {
    /// As Settings saves it: "display:ID", "window:ID" or "app:BUNDLE@DISPLAY".
    public let savedValue: String
    public let title: String
    /// The window's app and title, to find it again when macOS gives it another number.
    public var windowOwner: String?
    public var windowTitle: String?

    public var id: String { savedValue }

    public init(savedValue: String, title: String, windowOwner: String? = nil, windowTitle: String? = nil) {
        self.savedValue = savedValue
        self.title = title
        self.windowOwner = windowOwner
        self.windowTitle = windowTitle
    }
}

/// What Settings knows about the chosen sources besides their IDs. The app and the command line both read it here.
public struct CaptureChoices: Equatable, Sendable {
    public static let deviceNamesKey = "LuttyRecordDeviceNames.v1"
    public static let recentScreensKey = "LuttyRecordRecentScreens.v1"

    /// Set to None. A source that isn't here and has no saved ID was never chosen, so the default may be used.
    public var declined: Set<RecordStreamKind> = []
    /// The chosen window's app and title. `nil` when they weren't noted.
    public var windowOwner: String?
    public var windowTitle: String?
    /// Names by device ID, by saved screen, and by "application:BUNDLE".
    public var names: [String: String] = [:]

    public init() {}

    /// `camera`, `microphone` and `screen` are as Settings saves them, with `nil` for never chosen.
    public init(camera: String?, microphone: String?, screen: String?, deviceNames: [String: String],
                recentScreens: [RecordRecentScreenTarget]) {
        func isNone(_ saved: String?) -> Bool { saved == "none" || saved == "" }
        if isNone(camera) { declined.insert(.camera) }
        if isNone(microphone) { declined.insert(.microphone) }
        names = deviceNames
        for recent in recentScreens {
            names[recent.savedValue] = recent.title
            if recent.savedValue.hasPrefix("app:") {
                let bundle = recent.savedValue.dropFirst(4).split(separator: "@", maxSplits: 1).first.map(String.init) ?? ""
                names["application:\(bundle)"] = recent.title
            }
        }
        let known = recentScreens.first { $0.savedValue == screen }
        windowOwner = known?.windowOwner
        windowTitle = known?.windowTitle
    }
}

extension RecordScreenShareableTargets {
    /// Resolves the preferred display ID for an application target from its active/largest visible window,
    /// falling back to the main display when the targets list includes displays.
    public func preferredDisplayID(forApplication bundleIdentifier: String) -> UInt32? {
        let matchingWindows = windows.filter { $0.ownerBundleIdentifier == bundleIdentifier }
        let primaryWindow = matchingWindows.first(where: \.isActive)
            ?? matchingWindows.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) })
        if let window = primaryWindow, !window.frame.isEmpty {
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            if let hosting = displays.first(where: { !$0.frame.isEmpty && $0.frame.contains(center) }) {
                return UInt32(hosting.displayID)
            }
            if let overlapping = displays
                .filter({ !$0.frame.isEmpty && $0.frame.intersects(window.frame) })
                .max(by: { lhs, rhs in
                    let la = lhs.frame.intersection(window.frame)
                    let ra = rhs.frame.intersection(window.frame)
                    return (la.width * la.height) < (ra.width * ra.height)
                }) {
                return UInt32(overlapping.displayID)
            }
        }
        return (displays.first(where: \.isMain) ?? displays.first).map { UInt32($0.displayID) }
    }
}

/// What to say when a source someone chose isn't there.
public enum MissingSourceText {
    /// For example "Shure MV7 isn’t connected."
    ///
    /// - Parameter requestedID: A device ID, or a screen as "display:ID", "window:ID" or an app.
    public static func message(_ stream: RecordStreamKind, requestedID: String?, name: String?) -> String {
        switch stream {
        case .camera, .microphone:
            return "\(name ?? "The \(stream.sourceTitle.lowercased()) you chose") isn’t connected."
        case .screen:
            if requestedID?.hasPrefix("window:") == true { return "\(name.map { "“\($0)”" } ?? "The window you chose") isn’t open." }
            if requestedID?.hasPrefix("display:") == true { return "\(name ?? "The display you chose") isn’t connected." }
            return "\(name ?? "The app you chose") isn’t open."
        }
    }
}

/// What `RecordPreferences.screen` keeps when the screen choice changes.
///
/// The macOS system picker lasts only for the current session, so choosing a screen there leaves any previously
/// saved screen untouched. Deliberately choosing None clears it.
public enum SavedScreenChoice {
    public static func valueToSave(
        selectionSaved: String,
        isEphemeralPicker: Bool,
        missingScreen: String?,
        previousSaved: String?
    ) -> String? {
        if let missingScreen { return missingScreen }
        if isEphemeralPicker { return previousSaved }
        return selectionSaved
    }
}
