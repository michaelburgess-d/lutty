import AppKit
import Foundation
import LuttyDesignSystem

/// Transparent AppKit overlay attached to `NSStatusBarButton` for `MenuBarCompanion` (Plan 118 / Plan 131).
/// Routes left-clicks to the Lutty-styled companion popover, right-clicks (or Control-clicks) to the minimal
/// utility context menu, Option-left-clicks to the configured instant shortcut, and file drags to media ingestion.
@MainActor
package final class MenuBarDropTargetView: NSView {
    package var onTogglePopover: (() -> Void)?
    package var onContextMenu: (() -> Void)?
    package var onOptionClick: (() -> Void)?
    package var onDropURLs: (([URL]) -> Void)?

    private weak var statusButton: NSStatusBarButton?
    private var isDragHighlighted = false {
        didSet {
            guard isDragHighlighted != oldValue else { return }
            updateDragHighlight()
        }
    }

    package init(button: NSStatusBarButton) {
        self.statusButton = button
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = LuttyTheme.badgeCornerRadius
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    package override var isOpaque: Bool { false }

    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    package override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            onOptionClick?()
        } else if event.modifierFlags.contains(.control) {
            onContextMenu?()
        } else {
            onTogglePopover?()
        }
    }

    package override func rightMouseDown(with event: NSEvent) {
        onContextMenu?()
    }

    private func updateDragHighlight() {
        statusButton?.highlight(isDragHighlighted)
        if isDragHighlighted {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.24).cgColor
        } else {
            layer?.backgroundColor = nil
        }
    }

    // MARK: - NSDraggingDestination

    package override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.extractFileURLs(from: sender).isEmpty else {
            return []
        }
        isDragHighlighted = true
        return .copy
    }

    package override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let hasURLs = !Self.extractFileURLs(from: sender).isEmpty
        isDragHighlighted = hasURLs
        return hasURLs ? .copy : []
    }

    package override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
    }

    package override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragHighlighted = false
    }

    package override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !Self.extractFileURLs(from: sender).isEmpty
    }

    package override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        let urls = Self.extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }

    package override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
    }

    private static func extractFileURLs(from info: NSDraggingInfo) -> [URL] {
        let classes: [AnyClass] = [NSURL.self]
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        guard let objects = info.draggingPasteboard.readObjects(forClasses: classes, options: options) as? [URL] else {
            return []
        }
        return objects.map(\.standardizedFileURL)
    }
}
