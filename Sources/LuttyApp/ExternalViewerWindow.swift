import AppKit
import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI
import os

// MARK: - Display Discovery (UX-252)

/// Connected secondary display descriptor for **Show Viewer On…** (`UX-252`).
struct ExternalDisplayInfo: Identifiable, Equatable, Hashable, Sendable {
    let id: CGDirectDisplayID
    let name: String
    let frame: NSRect
}

/// Borderless, non-interactive `NSWindow` presenting a clean Zoom-to-Fit graded picture on a
/// secondary display or AirPlay TV without chrome, safe-zone guides, crop handles, or mode bars.
final class ExternalViewerWindow: NSWindow {
    var constrainsToScreenFrame = true

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        constrainsToScreenFrame ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }
}

// MARK: - External Viewer Controller (UX-252)

/// Manages the optional second-display clean viewer window (`UX-252`) for a `Workspace`.
/// Pure view state: never undoable, never recorded by Automation, and never renders chrome into output.
@MainActor
final class ExternalViewerController: ObservableObject {
    private final class TeardownBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var screenObserver: NSObjectProtocol?
        private weak var window: NSWindow?

        func setScreenObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = screenObserver
            screenObserver = observer
            lock.unlock()
            if let previous { NotificationCenter.default.removeObserver(previous) }
        }

        func setWindow(_ newWindow: NSWindow?) {
            lock.lock()
            window = newWindow
            lock.unlock()
        }

        func tearDownFromDeinit() {
            lock.lock()
            let observer = screenObserver
            let activeWindow = window
            screenObserver = nil
            window = nil
            lock.unlock()

            if let observer { NotificationCenter.default.removeObserver(observer) }
            guard let activeWindow else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    activeWindow.contentView = nil
                    activeWindow.orderOut(nil)
                    activeWindow.close()
                }
            } else {
                final class WindowCarrier: @unchecked Sendable {
                    let window: NSWindow
                    init(_ window: NSWindow) { self.window = window }
                }
                let carrier = WindowCarrier(activeWindow)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        carrier.window.contentView = nil
                        carrier.window.orderOut(nil)
                        carrier.window.close()
                    }
                }
            }
        }
    }

    static let noDisplayDisabledReason = "Connect a display or AirPlay to a TV first"

    @Published private(set) var activeDisplayID: CGDirectDisplayID?
    @Published private(set) var activeDisplayName: String?
    @Published private(set) var availableSecondaryDisplays: [ExternalDisplayInfo] = []

    private let teardownBox = TeardownBox()
    private var window: ExternalViewerWindow?
    private weak var workspace: Workspace?

    init(workspace: Workspace) {
        self.workspace = workspace
        refreshDisplays()
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScreenParametersChanged()
            }
        }
        teardownBox.setScreenObserver(observer)
    }

    deinit {
        teardownBox.tearDownFromDeinit()
    }

    var isActive: Bool { activeDisplayID != nil }

    /// Refreshes the list of secondary displays (excluding the display hosting the main app window).
    func refreshDisplays() {
        let screens = NSScreen.screens
        let mainScreenID = Self.mainWindowDisplayID(from: screens)
        var displays: [ExternalDisplayInfo] = []
        for screen in screens {
            guard let id = Self.displayID(for: screen) else { continue }
            if let mainScreenID, id == mainScreenID { continue }
            displays.append(ExternalDisplayInfo(id: id, name: screen.localizedName, frame: screen.frame))
        }
        availableSecondaryDisplays = displays
    }

    /// Opens or moves the clean viewer window onto the chosen secondary display.
    func present(on displayID: CGDirectDisplayID, workspace: Workspace) {
        self.workspace = workspace
        refreshDisplays()
        guard let screen = NSScreen.screens.first(where: { Self.displayID(for: $0) == displayID }) else {
            stop(disconnected: true)
            return
        }
        closeWindowOnly()

        let frame = screen.frame
        let outputWindow = ExternalViewerWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        outputWindow.constrainsToScreenFrame = false
        outputWindow.setFrame(frame, display: false)
        outputWindow.title = "Lutty Viewer — \(screen.localizedName)"
        outputWindow.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        outputWindow.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        outputWindow.ignoresMouseEvents = true
        outputWindow.hidesOnDeactivate = false
        outputWindow.isOpaque = true
        outputWindow.backgroundColor = .black
        outputWindow.hasShadow = false
        outputWindow.isReleasedWhenClosed = false

        let hosting = NSHostingView(rootView: ExternalViewerStage(workspace: workspace))
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        outputWindow.contentView = hosting
        outputWindow.orderFrontRegardless()

        window = outputWindow
        teardownBox.setWindow(outputWindow)
        workspace.objectWillChange.send()
        activeDisplayID = displayID
        activeDisplayName = screen.localizedName
        workspace.lastCommandNotice = "Viewer on \(screen.localizedName)"
    }

    /// Stops external display viewing and returns to **Main Window Only**.
    func stop(disconnected: Bool = false) {
        let wasActive = activeDisplayID != nil || window != nil
        closeWindowOnly()
        if wasActive || activeDisplayName != nil {
            workspace?.objectWillChange.send()
        }
        activeDisplayID = nil
        activeDisplayName = nil
        if wasActive, disconnected, let workspace {
            let message = "External display disconnected — showing viewer in main window"
            workspace.lastCommandNotice = message
            workspace.status = message
        }
    }

    private func closeWindowOnly() {
        let existing = window
        window = nil
        teardownBox.setWindow(nil)
        existing?.contentView = nil
        existing?.orderOut(nil)
        existing?.close()
    }

    private func handleScreenParametersChanged() {
        refreshDisplays()
        guard let activeID = activeDisplayID else { return }
        guard let screen = NSScreen.screens.first(where: { Self.displayID(for: $0) == activeID }) else {
            stop(disconnected: true)
            return
        }
        if activeDisplayName != screen.localizedName {
            workspace?.objectWillChange.send()
            activeDisplayName = screen.localizedName
        }
        if let window, window.frame != screen.frame {
            window.setFrame(screen.frame, display: false)
        }
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    private static func mainWindowDisplayID(from screens: [NSScreen]) -> CGDirectDisplayID? {
        if let screen = NSApp.mainWindow?.screen ?? NSApp.keyWindow?.screen,
           let id = displayID(for: screen) {
            return id
        }
        return screens.first.flatMap(displayID(for:))
    }
}

// MARK: - Clean External Stage Surface

/// Clean full-screen mirror of the graded picture at Zoom to Fit (`UX-252`).
/// Never renders safe-zone guides, crop handles, retouch/brush overlays, or mode bars.
@MainActor
private struct ExternalViewerStage: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        ZStack {
            Color.black
            if workspace.multiPreviewEffective {
                MultiPreview(workspace: workspace, cleanExternalOutput: true)
            } else if workspace.selection != nil {
                Viewer(workspace: workspace, cleanExternalOutput: true)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Workspace Extension & Menu Builder

@MainActor
extension Workspace {
    private static let externalViewerControllers = NSMapTable<AnyObject, ExternalViewerController>.weakToStrongObjects()

    /// Shared per-workspace second-display viewer controller (`UX-252`).
    var externalViewer: ExternalViewerController {
        if let existing = Self.externalViewerControllers.object(forKey: self) {
            return existing
        }
        let created = ExternalViewerController(workspace: self)
        Self.externalViewerControllers.setObject(created, forKey: self)
        return created
    }

    /// Active external display name for InfoTray Identity slot 1 (`"· Viewer on <Name>"`), or `nil` when off.
    var externalViewerDisplayName: String? {
        externalViewer.activeDisplayName
    }

    /// Switches clean external viewing onto `displayID` (or returns to Main Window Only when `nil`).
    func setExternalViewerDisplay(_ displayID: CGDirectDisplayID?) {
        if let displayID {
            externalViewer.present(on: displayID, workspace: self)
        } else {
            externalViewer.stop(disconnected: false)
        }
    }
}

/// Reusable **Show Viewer On** menu entries mounted in `LayoutCommands` (`View › Show Viewer On ›`)
/// and the transport's Preview group menu (`UX-252`).
@MainActor
struct ShowViewerOnMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var controller: ExternalViewerController

    init(workspace: Workspace) {
        self.workspace = workspace
        _controller = ObservedObject(wrappedValue: workspace.externalViewer)
    }

    var body: some View {
        let displays = controller.availableSecondaryDisplays
        if displays.isEmpty {
            Menu("Show Viewer On") {
                Text(ExternalViewerController.noDisplayDisabledReason)
            }
            .disabled(true)
            .help(ExternalViewerController.noDisplayDisabledReason)
        } else {
            Menu("Show Viewer On") {
                Button {
                    workspace.setExternalViewerDisplay(nil)
                } label: {
                    if controller.activeDisplayID == nil {
                        Label("Main Window Only", systemImage: "checkmark")
                    } else {
                        Text("Main Window Only")
                    }
                }
                Divider()
                ForEach(displays) { display in
                    Button {
                        workspace.setExternalViewerDisplay(display.id)
                    } label: {
                        if controller.activeDisplayID == display.id {
                            Label(display.name, systemImage: "checkmark")
                        } else {
                            Text(display.name)
                        }
                    }
                }
            }
            .help("Show a clean, chrome-free Zoom-to-Fit picture on another display or AirPlay TV.")
        }
    }
}
