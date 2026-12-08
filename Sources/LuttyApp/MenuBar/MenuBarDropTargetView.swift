import AppKit
import Foundation

/// Transparent AppKit overlay attached to `NSStatusBarButton` for `MenuBarCompanion` (Plan 118 / Plan 131).
/// Routes left-clicks to the Lutty-styled companion popover, right-clicks (or Control-clicks) to the minimal
/// utility context menu, Option-left-clicks to the configured instant shortcut, and file drags to media ingestion.
@MainActor
final class MenuBarDropTargetView: NSView {
    var onTogglePopover: (() -> Void)?
    var onContextMenu: (() -> Void)?
    var onOptionClick: (() -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    private weak var statusButton: NSStatusBarButton?
    private var isDragHighlighted = false {
        didSet {
            guard isDragHighlighted != oldValue else { return }
            updateDragHighlight()
        }
    }

    init(button: NSStatusBarButton) {
        self.statusButton = button
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = LuttyTheme.badgeCornerRadius
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            onOptionClick?()
        } else if event.modifierFlags.contains(.control) {
            onContextMenu?()
        } else {
            onTogglePopover?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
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

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.extractFileURLs(from: sender).isEmpty else {
            return []
        }
        isDragHighlighted = true
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let hasURLs = !Self.extractFileURLs(from: sender).isEmpty
        isDragHighlighted = hasURLs
        return hasURLs ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragHighlighted = false
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !Self.extractFileURLs(from: sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        let urls = Self.extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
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
