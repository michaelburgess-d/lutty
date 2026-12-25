import AppKit
import CoreGraphics
import Foundation
import LuttyCore
import os
import LuttyRecord
import LuttyDesignSystem

/// Dedicated `NSWindow` subclass identifying Lutty Stream's shareable output window so
/// picker-based screen capture exclusion never hides Stream's output from meeting apps.
package final class StreamOutputWindow: NSWindow {
    package var constrainsToScreenFrame = true

    package override var canBecomeMain: Bool { false }

    package override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        constrainsToScreenFrame ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }
}

/// Manages Lutty Stream's active output `NSWindow` — either a borderless full-display window
/// covering Lutty's virtual display (or a secondary physical display) or a resizable, aspect-locked
/// `"Lutty Output"` window in Output Window fallback mode.
@MainActor
package final class StreamOutputWindowController {
    private final class TeardownBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var closeObserver: NSObjectProtocol?
        private var screenObserver: NSObjectProtocol?
        private weak var window: NSWindow?

        func setObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = closeObserver
            closeObserver = observer
            lock.unlock()
            if let previous {
                NotificationCenter.default.removeObserver(previous)
            }
        }

        func setScreenObserver(_ observer: NSObjectProtocol?) {
            lock.lock()
            let previous = screenObserver
            screenObserver = observer
            lock.unlock()
            if let previous {
                NotificationCenter.default.removeObserver(previous)
            }
        }

        func setWindow(_ newWindow: NSWindow?) {
            lock.lock()
            window = newWindow
            lock.unlock()
        }

        func tearDownFromDeinit() {
            lock.lock()
            let observer = closeObserver
            let screens = screenObserver
            let activeWindow = window
            closeObserver = nil
            screenObserver = nil
            window = nil
            lock.unlock()

            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
            if let screens {
                NotificationCenter.default.removeObserver(screens)
            }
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
                        let win = carrier.window
                        win.contentView = nil
                        win.orderOut(nil)
                        win.close()
                    }
                }
            }
        }
    }

    private let teardownBox = TeardownBox()
    private var window: StreamOutputWindow?
    private var surfaceView: LiveCompositorSurfaceNSView?
    private weak var surfaceHub: LiveCompositor.SurfaceHub?
    private var targetDisplayID: CGDirectDisplayID?
    private var isProgrammaticClose = false

    package var isOpen: Bool { window != nil }

    /// True when the active output window is still open and on screen (or miniaturised) after waking from sleep.
    package var isOutputWindowPresent: Bool {
        guard let window else { return false }
        return window.isVisible || window.isMiniaturized
    }

    deinit {
        teardownBox.tearDownFromDeinit()
    }

    /// Presents a borderless, opaque, non-interactive black window covering the entire target display.
    package func presentFullDisplay(
        displayID: CGDirectDisplayID,
        fallbackSize _: StreamDisplaySize,
        surfaceHub: LiveCompositor.SurfaceHub
    ) throws {
        close()

        guard let targetFrame = Self.cocoaFrame(forDisplayID: displayID) else {
            throw StreamFormatError.virtualDisplayCreationFailed(
                "Output display \(displayID) frame is unavailable."
            )
        }
        let outputWindow = StreamOutputWindow(
            contentRect: targetFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        outputWindow.constrainsToScreenFrame = false
        outputWindow.setFrame(targetFrame, display: false)
        outputWindow.title = StreamFormatConfiguration.defaultDisplayName
        outputWindow.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        outputWindow.sharingType = .readOnly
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

        let view = LiveCompositorSurfaceNSView(frame: NSRect(origin: .zero, size: targetFrame.size))
        view.autoresizingMask = [.width, .height]
        view.attach(to: surfaceHub)
        outputWindow.contentView = view
        outputWindow.orderFrontRegardless()

        self.window = outputWindow
        self.surfaceView = view
        self.surfaceHub = surfaceHub
        self.targetDisplayID = displayID
        teardownBox.setWindow(outputWindow)

        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let win = self.window, let trackedID = self.targetDisplayID else { return }
                if let updatedFrame = Self.cocoaFrame(forDisplayID: trackedID), win.frame != updatedFrame {
                    win.setFrame(updatedFrame, display: false)
                }
            }
        }
        teardownBox.setScreenObserver(screenObserver)
    }

    /// Presents a titled, resizable, aspect-locked `"Lutty Output"` window for Output Window fallback mode.
    package func presentWindowed(
        size: StreamDisplaySize,
        surfaceHub: LiveCompositor.SurfaceHub,
        onUserClosed: @escaping @MainActor () -> Void
    ) {
        close()

        let visibleFrame: NSRect = autoreleasepool {
            NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1440, height: 900)
        }
        let maxW = max(320.0, visibleFrame.width * 0.75)
        let maxH = max(180.0, visibleFrame.height * 0.75)
        let aspect = max(0.1, size.aspectRatio)
        let scale = min(1.0, min(maxW / CGFloat(size.width), maxH / CGFloat(size.height)))
        let initialWidth = max(320.0, (CGFloat(size.width) * scale).rounded())
        let initialHeight = max(180.0, (initialWidth / CGFloat(aspect)).rounded())
        let originX = (visibleFrame.midX - initialWidth * 0.5).rounded()
        let originY = (visibleFrame.midY - initialHeight * 0.5).rounded()
        let contentRect = NSRect(x: originX, y: originY, width: initialWidth, height: initialHeight)

        let outputWindow = StreamOutputWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        outputWindow.title = StreamFormatConfiguration.defaultWindowTitle
        outputWindow.contentAspectRatio = size.cgSize
        outputWindow.minSize = NSSize(
            width: 320,
            height: max(180, (320.0 / CGFloat(aspect)).rounded())
        )
        outputWindow.sharingType = .readOnly
        outputWindow.isOpaque = true
        outputWindow.backgroundColor = .black
        outputWindow.isReleasedWhenClosed = false

        let view = LiveCompositorSurfaceNSView(frame: NSRect(origin: .zero, size: contentRect.size))
        view.autoresizingMask = [.width, .height]
        view.attach(to: surfaceHub)
        outputWindow.contentView = view

        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: outputWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isProgrammaticClose else { return }
                self.detachAndClearState()
                onUserClosed()
            }
        }
        teardownBox.setObserver(observer)
        teardownBox.setWindow(outputWindow)

        self.window = outputWindow
        self.surfaceView = view
        self.surfaceHub = surfaceHub

        outputWindow.makeKeyAndOrderFront(nil)
    }

    /// Closes any active output window and detaches its surface layer immediately. Safe to call repeatedly.
    package func close() {
        isProgrammaticClose = true
        defer { isProgrammaticClose = false }

        let activeWindow = window
        detachAndClearState()
        activeWindow?.contentView = nil
        activeWindow?.orderOut(nil)
        activeWindow?.close()
    }

    private func detachAndClearState() {
        teardownBox.setObserver(nil)
        teardownBox.setScreenObserver(nil)
        teardownBox.setWindow(nil)
        surfaceView?.detach()
        surfaceView = nil
        surfaceHub = nil
        targetDisplayID = nil
        window = nil
    }

    /// Resolves the Cocoa screen frame for `displayID` without retaining any `NSScreen` beyond `autoreleasepool`.
    /// Returns `nil` when the display is unavailable or has empty bounds (never falls back to origin `.zero`).
    private static func cocoaFrame(forDisplayID displayID: CGDirectDisplayID) -> NSRect? {
        let matchedFrame: NSRect? = autoreleasepool {
            for screen in NSScreen.screens {
                if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                   CGDirectDisplayID(number.uint32Value) == displayID {
                    return screen.frame
                }
            }
            return nil
        }
        if let matchedFrame, matchedFrame.width > 0, matchedFrame.height > 0 {
            return matchedFrame
        }

        let cgBounds = CGDisplayBounds(displayID)
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return StreamDisplayPlacement.cocoaFrame(
            fromCGDisplayBounds: cgBounds,
            primaryDisplayHeight: primaryHeight
        )
    }

    package init() {}
}
