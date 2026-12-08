import AppKit
import Foundation
import SwiftUI

/// Share… for finished output: the system share sheet (AirDrop, Messages, Mail and other installed services) with
/// only the given output files, never the source or the library. Sharing changes no saved state, so it has no undo
/// or Automation entry; cancelling the sheet does nothing.
package struct ShareButton: View {
    package let urls: [URL]
    package var showsTitle = true

    @StateObject private var presentation = Presentation()

    package var body: some View {
        Button {
            Self.present(urls: urls, relativeTo: presentation.anchorView, onMissing: { _ in
                presentation.vanished = true
            })
        } label: {
            if showsTitle {
                Label("Share…", systemImage: "square.and.arrow.up")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .buttonStyle(LuttyButtonStyle())
        .disabled(presentation.vanished)
        .background(SharePickerAnchorView(presentation: presentation))
        .onChange(of: urls) { presentation.vanished = false }
        .accessibilityLabel("Share")
        .optionTooltip("Share…", detail: "Send the finished file with AirDrop, Messages, Mail or another service.")
    }

    /// Re-checks file existence at click time and opens `NSSharingServicePicker` anchored to `anchorView` (or the
    /// current mouse position in the active window when triggered from a context menu). Never opens a broken share
    /// sheet if any output file vanished on disk.
    @MainActor
    package static func present(
        urls: [URL],
        relativeTo anchorView: NSView? = nil,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        onMissing: (([URL]) -> Void)? = nil
    ) {
        let missing = urls.filter { !exists($0) }
        guard !urls.isEmpty, missing.isEmpty else {
            presentMissingFilesAlert(missing: missing)
            onMissing?(missing)
            return
        }

        if let anchorView, anchorView.window != nil {
            let picker = NSSharingServicePicker(items: urls)
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
            return
        }

        // Context menus tear down their NSMenu on selection; present on the next runloop turn anchored at the click.
        DispatchQueue.main.async {
            let missingNow = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
            guard missingNow.isEmpty else {
                presentMissingFilesAlert(missing: missingNow)
                return
            }
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible),
                  let contentView = window.contentView else { return }
            let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let localPoint = contentView.convert(windowPoint, from: nil)
            let bounds = contentView.bounds
            let x = min(max(localPoint.x, bounds.minX), max(bounds.minX, bounds.maxX - 1))
            let y = min(max(localPoint.y, bounds.minY), max(bounds.minY, bounds.maxY - 1))
            let picker = NSSharingServicePicker(items: urls)
            picker.show(relativeTo: NSRect(x: x, y: y, width: 1, height: 1), of: contentView, preferredEdge: .minY)
        }
    }

    /// The files a row may share: a finished export's output while it is still on disk. Waiting, rendering, failed
    /// and cancelled rows share nothing.
    package static func shareableOutputs(finished: Bool, outputs: [URL],
                                 exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [URL] {
        guard finished else { return [] }
        let present = outputs.filter(exists)
        return present.count == outputs.count ? present : []
    }

    @MainActor
    private static func presentMissingFilesAlert(missing: [URL]) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        if missing.count == 1, let file = missing.first {
            alert.messageText = "Exported file not found"
            alert.informativeText = "\(file.lastPathComponent) was moved or deleted and can no longer be shared."
        } else {
            alert.messageText = "Exported files not found"
            alert.informativeText = "One or more finished files were moved or deleted and can no longer be shared."
        }
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @MainActor
    fileprivate final class Presentation: ObservableObject {
        weak var anchorView: NSView?
        @Published var vanished = false
    }

    package init(urls: [URL], showsTitle: Bool = true) {
        self.urls = urls
        self.showsTitle = showsTitle
    }
}

private struct SharePickerAnchorView: NSViewRepresentable {
    let presentation: ShareButton.Presentation

    func makeNSView(context: Context) -> NSView {
        let view = NonInteractiveAnchorView()
        presentation.anchorView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        presentation.anchorView = nsView
    }
}

private final class NonInteractiveAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
