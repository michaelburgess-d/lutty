import AppKit
import SwiftUI

struct PreviewFullscreenButton: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let full = workspace.previewFullscreen
        // A plain icon, like the other controls below the preview (`PreviewControls`).
        TrayIconButton(title: full ? "Exit Full Screen" : "Full Screen Preview",
                       systemImage: full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       detail: full ? "Show the media selector, inspector and rail again. Escape does the same."
                           : "Hide the media selector, inspector and rail. Press Escape to return.",
                       active: full, action: workspace.togglePreviewFullscreen)
            .disabled(workspace.selection == nil)
            .accessibilityIdentifier("lutty.stage.fullscreen")
    }
}

struct PreviewWindowProbe: NSViewRepresentable {
    let workspace: Workspace
    var connected: (NSWindow) -> Void = { _ in }

    func makeNSView(context: Context) -> Probe { Probe(workspace: workspace, connected: connected) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private weak var workspace: Workspace?
        private let connected: (NSWindow) -> Void
        private var addedFullSizeContent = false

        init(workspace: Workspace, connected: @escaping (NSWindow) -> Void) {
            self.workspace = workspace
            self.connected = connected
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            center.addObserver(self, selector: #selector(didEnter), name: NSWindow.didEnterFullScreenNotification,
                               object: window)
            center.addObserver(self, selector: #selector(didExit), name: NSWindow.didExitFullScreenNotification,
                               object: window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                workspace?.connectPreviewWindow(window)
                connected(window)
            }
        }

        @objc private func didEnter(_ note: Notification) {
            guard let window else { return }
            if !window.styleMask.contains(.fullSizeContentView) {
                addedFullSizeContent = true
                window.styleMask.insert(.fullSizeContentView)
            }
            workspace?.updateNativeFullscreen(true, window: window)
        }

        @objc private func didExit(_ note: Notification) {
            guard let window else { return }
            if addedFullSizeContent {
                addedFullSizeContent = false
                window.styleMask.remove(.fullSizeContentView)
            }
            workspace?.updateNativeFullscreen(false, window: window)
        }
    }
}
