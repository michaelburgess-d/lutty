import AppKit
import Foundation
import LuttyDesignSystem

/// Transparent AppKit overlay attached to `NSStatusBarButton` for `MenuBarCompanion` (Plan 118).
/// Handles file drag-and-drop onto the menu bar icon, Option-click quick actions, and normal
/// left/right clicks that pop up a freshly built native `NSMenu`.
@MainActor
package final class MenuBarDropTargetView: NSView {
    package var onOpenMenu: (() -> Void)?
    package var onOptionClick: (() -> Void)?
    package var onDropURLs: (([URL]) -> Void)?

    private weak var statusButton: NSStatusBarButton?

    package init(button: NSStatusBarButton) {
        self.statusButton = button
        super.init(frame: button.bounds)
        autoresizingMask = [.width, .height]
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
        handleClick(event: event)
    }

    package override func rightMouseDown(with event: NSEvent) {
        handleClick(event: event)
    }

    private func handleClick(event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            onOptionClick?()
        } else {
            onOpenMenu?()
        }
    }

    // MARK: - NSDraggingDestination

    package override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !Self.extractFileURLs(from: sender).isEmpty else {
            return []
        }
        statusButton?.highlight(true)
        return .copy
    }

    package override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.extractFileURLs(from: sender).isEmpty ? [] : .copy
    }

    package override func draggingExited(_ sender: NSDraggingInfo?) {
        statusButton?.highlight(false)
    }

    package override func draggingEnded(_ sender: NSDraggingInfo) {
        statusButton?.highlight(false)
    }

    package override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !Self.extractFileURLs(from: sender).isEmpty
    }

    package override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        statusButton?.highlight(false)
        let urls = Self.extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }

    package override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        statusButton?.highlight(false)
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
