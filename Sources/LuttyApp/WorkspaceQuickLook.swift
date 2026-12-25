import AppKit
import Foundation
import LuttyCore
import QuickLookUI

/// Presents the unmodified original file in macOS Quick Look (`⌘Y`, Plan 53 + Plan 94)
/// while keeping Space reserved for playback.
@MainActor
final class QuickLookOriginalController: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private weak var workspace: Workspace?
    private weak var attachedWindow: NSWindow?
    private nonisolated(unsafe) var windowCloseObserver: NSObjectProtocol?
    private var currentURL: URL?

    init(workspace: Workspace) {
        self.workspace = workspace
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if QLPreviewPanel.sharedPreviewPanelExists(),
                   let panel = QLPreviewPanel.shared() {
                    if panel.dataSource === self { panel.dataSource = nil }
                    if panel.delegate === self { panel.delegate = nil }
                }
            }
        }
    }

    func attach(to window: NSWindow) {
        guard attachedWindow !== window else { return }
        detachFromWindow()
        attachedWindow = window
        // Preserve any existing nextResponder on the workspace window.
        nextResponder = window.nextResponder
        window.nextResponder = self
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.detachAll()
            }
        }
    }

    func detachAll() {
        detachFromPanel()
        detachFromWindow()
    }

    private func detachFromWindow() {
        if let observer = windowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            windowCloseObserver = nil
        }
        if let window = attachedWindow {
            if window.nextResponder === self {
                window.nextResponder = nextResponder
            } else {
                var cursor = window.nextResponder
                while let current = cursor {
                    if current.nextResponder === self {
                        current.nextResponder = nextResponder
                        break
                    }
                    cursor = current.nextResponder
                }
            }
        }
        nextResponder = nil
        attachedWindow = nil
    }

    private func detachFromPanel() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared() else { return }
        if panel.dataSource === self || panel.delegate === self {
            if panel.isVisible { panel.orderOut(nil) }
            if panel.dataSource === self { panel.dataSource = nil }
            if panel.delegate === self { panel.delegate = nil }
        }
    }

    func toggle(url: URL?) {
        let url = url?.mediaFile
        if QLPreviewPanel.sharedPreviewPanelExists(),
           let panel = QLPreviewPanel.shared(),
           panel.isVisible,
           panel.dataSource === self || (panel.currentController as AnyObject?) === self {
            if let url, url.isFileURL, url != currentURL, FileManager.default.fileExists(atPath: url.path) {
                currentURL = url
                panel.reloadData()
                panel.refreshCurrentPreviewItem()
                return
            }
            panel.orderOut(nil)
            return
        }
        guard let url, url.isFileURL, FileManager.default.fileExists(atPath: url.path),
              let panel = QLPreviewPanel.shared() else { return }
        currentURL = url
        panel.updateController()
        if panel.dataSource !== self { panel.dataSource = self }
        if panel.delegate !== self { panel.delegate = self }
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func updateIfVisible(url: URL?) {
        let url = url?.mediaFile
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared(),
              panel.isVisible,
              panel.dataSource === self else { return }
        guard let url, url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            currentURL = nil
            panel.orderOut(nil)
            return
        }
        guard url != currentURL else { return }
        currentURL = url
        panel.reloadData()
        panel.refreshCurrentPreviewItem()
    }

    // MARK: - QLPreviewPanelController (Responder Chain Ownership)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
            panel.reloadData()
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            if panel.dataSource === self { panel.dataSource = nil }
            if panel.delegate === self { panel.delegate = nil }
        }
    }

    // MARK: - QLPreviewPanelDataSource & QLPreviewPanelDelegate

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { currentURL == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { currentURL as NSURL? }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        nonisolated(unsafe) let targetEvent = event
        return MainActor.assumeIsolated {
            guard let panel, let targetEvent, targetEvent.type == .keyDown else { return false }
            let bindings = LuttySettings.shared.shortcuts.bindings(for: .quickLookOriginal)
            let chords = [
                ShortcutRouter.chord(targetEvent, physical: true),
                ShortcutRouter.chord(targetEvent, physical: false),
            ].compactMap { $0 }
            if chords.contains(where: { bindings.contains($0) }) {
                if !targetEvent.isARepeat {
                    panel.orderOut(nil)
                }
                return true
            }
            let modifiers = targetEvent.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers.isEmpty {
                if targetEvent.keyCode == 123 {
                    workspace?.navigateMedia(by: -1, extending: false)
                    return true
                }
                if targetEvent.keyCode == 124 {
                    workspace?.navigateMedia(by: 1, extending: false)
                    return true
                }
            }
            return false
        }
    }
}

@MainActor
extension Workspace {
    func toggleQuickLookOriginal(_ url: URL? = nil) {
        quickLookOriginal.toggle(url: url ?? selection)
    }

    func quickLookOriginalSelectionChanged() {
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return }
        quickLookOriginal.updateIfVisible(url: selection)
    }
}
