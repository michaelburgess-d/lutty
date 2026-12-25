import CoreGraphics
import Foundation
import LuttyCore

/// Whether the programme would show anything, what is missing, and how to fix it. "Ready" is only ever said when a
/// picture would reach the meeting.
public struct StreamReadiness: Equatable, Sendable {
    public enum SourceState: Equatable, Sendable {
        case ready(name: String)
        case notChosen
        /// Chosen, but unplugged or closed.
        case missing(name: String)
        /// macOS hasn't asked yet.
        case notAsked(name: String)
        case notAllowed(name: String)

        public var isReady: Bool {
            if case .ready = self { return true }
            return false
        }
    }

    public enum Fix: Equatable, Sendable {
        case allowCamera
        case openCameraSettings
        case chooseCamera
        case allowScreen
        case openScreenSettings
        case chooseScreen
        case chooseLayout
        case chooseOutput

        /// The button's title.
        public var title: String {
            switch self {
            case .allowCamera: "Allow Camera"
            case .openCameraSettings, .openScreenSettings: "Open System Settings"
            case .chooseCamera: "Choose Camera"
            case .allowScreen: "Allow Screen Recording"
            case .chooseScreen: "Choose Screen"
            case .chooseLayout: "Choose Layout"
            case .chooseOutput: "Choose Output"
            }
        }
    }

    public struct Input: Equatable, Sendable {
        public var camera: SourceState
        public var screen: SourceState
        public var hasContent: Bool
        /// The layout has a visible place for each.
        public var layoutShowsCamera: Bool
        public var layoutShowsScreenOrContent: Bool
        /// The layout draws a picture of its own: a background file, a title card or added text and images.
        public var hasOwnPicture: Bool
        /// The file name of a picture placed on the layout that is gone, so people wouldn't see it.
        public var missingPicture: String?
        /// Why the chosen output can't open. `nil` when it can.
        public var outputProblem: String?
        /// Words the message for what people see now, not what they would see.
        public var isOnAir: Bool

        public init(
            camera: SourceState,
            screen: SourceState,
            hasContent: Bool = false,
            layoutShowsCamera: Bool = true,
            layoutShowsScreenOrContent: Bool = true,
            hasOwnPicture: Bool = false,
            missingPicture: String? = nil,
            outputProblem: String? = nil,
            isOnAir: Bool = false
        ) {
            self.camera = camera
            self.screen = screen
            self.hasContent = hasContent
            self.layoutShowsCamera = layoutShowsCamera
            self.layoutShowsScreenOrContent = layoutShowsScreenOrContent
            self.hasOwnPicture = hasOwnPicture
            self.missingPicture = missingPicture
            self.outputProblem = outputProblem
            self.isOnAir = isOnAir
        }
    }

    public enum Level: Equatable, Sendable {
        case ready
        /// Something shows, but not everything the layout has room for.
        case partial
        /// Nothing would show, so going on air is refused.
        case blocked
    }

    /// One line of the checklist. Only places in the current layout are listed.
    public struct Item: Equatable, Identifiable, Sendable {
        public let title: String
        public let value: String
        public let isReady: Bool
        public let fix: Fix?

        public var id: String { title }
    }

    public let level: Level
    /// What is missing and what people would see. `nil` when everything is ready.
    public let message: String?
    public let fix: Fix?
    public let items: [Item]

    public var canGoOnAir: Bool { level != .blocked }

    public static func evaluate(_ input: Input) -> StreamReadiness {
        var items: [Item] = []
        if input.layoutShowsCamera {
            items.append(Item(title: "Camera", value: describe(input.camera), isReady: input.camera.isReady,
                              fix: cameraFix(input.camera)))
        }
        let contentFillsScreen = input.hasContent && !input.screen.isReady
        if input.layoutShowsScreenOrContent {
            items.append(contentFillsScreen
                ? Item(title: "Screen", value: "Showing your content file", isReady: true, fix: nil)
                : Item(title: "Screen", value: describe(input.screen), isReady: input.screen.isReady,
                       fix: screenFix(input.screen)))
        }

        if let picture = input.missingPicture {
            items.append(Item(title: "Picture", value: "\(picture) is missing", isReady: false, fix: .chooseLayout))
        }

        let cameraShows = input.layoutShowsCamera && input.camera.isReady
        let screenShows = input.layoutShowsScreenOrContent && (input.screen.isReady || input.hasContent)

        if let problem = input.outputProblem {
            return StreamReadiness(level: .blocked, message: problem, fix: .chooseOutput, items: items)
        }
        guard cameraShows || screenShows || input.hasOwnPicture else {
            return blocked(input, items: items)
        }
        // A layout made only of a background or title card is a deliberate choice, so nothing is missing from it.
        guard let missing = items.first(where: { !$0.isReady }) else {
            return StreamReadiness(level: .ready, message: nil, fix: nil, items: items)
        }
        if missing.title == "Picture", let picture = input.missingPicture {
            return StreamReadiness(level: .partial,
                                   message: "\(picture) is missing, so people \(input.isOnAir ? "don’t" : "won’t") see it.",
                                   fix: missing.fix, items: items)
        }
        let message = "\(problem(missing.title, camera: input.camera, screen: input.screen)) "
            + "People \(input.isOnAir ? "see" : "will see") \(shown(camera: cameraShows, screen: input.screen.isReady && screenShows, content: contentFillsScreen && screenShows)) only."
        return StreamReadiness(level: .partial, message: message, fix: missing.fix, items: items)
    }

    // MARK: Words

    private static func blocked(_ input: Input, items: [Item]) -> StreamReadiness {
        let message: String
        let fix: Fix?
        let black = input.isOnAir ? "People see a black picture." : "People would see a black picture."
        let purpose = input.isOnAir ? "" : " to go on air"
        switch (input.layoutShowsCamera, input.layoutShowsScreenOrContent) {
        case (true, true):
            fix = cameraFix(input.camera) ?? screenFix(input.screen)
            message = switch input.camera {
            case .notAsked, .notAllowed: "\(black) Allow the camera or choose a screen\(purpose)."
            default: "\(black) Choose a camera or a screen\(purpose)."
            }
        case (true, false):
            fix = cameraFix(input.camera)
            message = "\(black) \(problem("Camera", camera: input.camera, screen: input.screen))"
        case (false, true):
            fix = screenFix(input.screen)
            message = "\(black) \(problem("Screen", camera: input.camera, screen: input.screen))"
        case (false, false):
            fix = .chooseLayout
            message = "\(black) This layout has no camera, screen or background."
        }
        return StreamReadiness(level: .blocked, message: message, fix: fix, items: items)
    }

    private static func describe(_ state: SourceState) -> String {
        switch state {
        case .ready(let name): name
        case .notChosen: "Not chosen"
        case .missing(let name): "\(name) isn’t available"
        case .notAsked: "Not allowed yet"
        case .notAllowed: "Not allowed"
        }
    }

    private static func problem(_ title: String, camera: SourceState, screen: SourceState) -> String {
        if title == "Camera" {
            return switch camera {
            case .ready: ""
            case .notChosen: "No camera is chosen."
            case .missing(let name): "\(name) isn’t available."
            case .notAsked, .notAllowed: "Lutty isn’t allowed to use the camera."
            }
        }
        return switch screen {
        case .ready: ""
        case .notChosen: "No screen is chosen."
        case .missing(let name): "\(name) isn’t available."
        case .notAsked, .notAllowed: "Lutty isn’t allowed to record the screen."
        }
    }

    private static func shown(camera: Bool, screen: Bool, content: Bool) -> String {
        if camera { return "the camera" }
        if screen { return "the screen" }
        if content { return "your content file" }
        return "the background"
    }

    private static func cameraFix(_ state: SourceState) -> Fix? {
        switch state {
        case .ready: nil
        case .notChosen, .missing: .chooseCamera
        case .notAsked: .allowCamera
        case .notAllowed: .openCameraSettings
        }
    }

    private static func screenFix(_ state: SourceState) -> Fix? {
        switch state {
        case .ready: nil
        case .notChosen, .missing: .chooseScreen
        case .notAsked: .allowScreen
        case .notAllowed: .openScreenSettings
        }
    }
}

// MARK: - Going off air

/// Why a broadcast ended without the person asking. Each is shown until dismissed, with a way back on air.
public enum UnexpectedOffAir: Equatable, Sendable {
    case outputWindowClosed
    case virtualDisplayClosed
    case outputFailed(String)

    public static let title = "You’re off air"

    public var message: String {
        switch self {
        case .outputWindowClosed: "The output window was closed."
        case .virtualDisplayClosed: "macOS closed the virtual display."
        case .outputFailed(let reason): "The output couldn’t be opened again. \(reason)"
        }
    }

    public static let actionTitle = "Go On Air Again"

    /// Checks after the Mac wakes whether the active output display or window still exists.
    /// Returns `nil` when the output is still present, or the off-air reason when it vanished.
    public static func afterWake(
        route: StreamOutputRoute?,
        onlineDisplayIDs: Set<CGDirectDisplayID>,
        outputWindowOpen: Bool
    ) -> UnexpectedOffAir? {
        guard let route else { return .outputWindowClosed }
        switch route {
        case .virtualDisplay(let displayID, _, _, _):
            return (onlineDisplayIDs.contains(displayID) && outputWindowOpen) ? nil : .virtualDisplayClosed
        case .realDisplay(let displayID, let name, _):
            return (onlineDisplayIDs.contains(displayID) && outputWindowOpen)
                ? nil
                : .outputFailed("\(name) isn’t connected.")
        case .outputWindow:
            return outputWindowOpen ? nil : .outputWindowClosed
        }
    }
}

// MARK: - Whole-display advice

/// Advice shown in Stream's readiness area while a whole display is chosen.
/// Never blocks going on air, never changes `StreamReadiness.level`, and isn't announced as an error.
public enum WholeDisplayAdvice {
    public static let message = "Notifications and other windows on this display will show."
    public static let actionTitle = "Share One App Instead"

    public static func shouldShow(
        screenTargetKind: RecordDeviceMetadata.ScreenTargetKind?,
        dismissedForSession: Bool
    ) -> Bool {
        !dismissedForSession && screenTargetKind == .display
    }
}
