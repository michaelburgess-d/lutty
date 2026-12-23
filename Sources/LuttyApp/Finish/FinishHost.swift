import AppKit
import LuttyDesignSystem
import SwiftUI

/// Lays the finishing screen over the window, as the Camera page is laid over it. The project keeps its place.
struct FinishHost: ViewModifier {
    @ObservedObject var finish: FinishScreen

    init(workspace: Workspace) {
        finish = workspace.finish
        // Watches exports from the start, whichever tab they come from.
        _ = workspace.exportWake
    }

    func body(content: Content) -> some View {
        content
            .opacity(finish.isOpen ? 0 : 1)
            .allowsHitTesting(!finish.isOpen)
            // Tab must not reach controls nobody sees.
            .disabled(finish.isOpen && NSApp.isFullKeyboardAccessEnabled)
            .accessibilityHidden(finish.isOpen)
            .overlay {
                if finish.isOpen { FinishView(finish: finish, workspace: finish.workspace).transition(.opacity) }
            }
            .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.16), value: finish.isOpen)
            .background(FinishWindowReader(finish: finish))
            .onChange(of: finish.workspace.activeProject?.id) { finish.projectChanged() }
    }
}

private struct FinishWindowReader: NSViewRepresentable {
    let finish: FinishScreen

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.finish = finish
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        weak var finish: FinishScreen?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            finish?.window = window
        }
    }
}

/// The way back while a photo of the set is open in the editor.
struct FinishReturnButton: View {
    @ObservedObject var finish: FinishScreen

    var body: some View {
        if finish.isAway {
            HStack(spacing: 0) {
                PreviewTopStripButton("Back to Style & Send", systemImage: "arrow.left", isSelected: true, action: finish.comeBack)
                    .fixedSize()
                    .optionTooltip("Back to Style & Send", detail: "The set as you left it, with this photo's new edits.")
                    .accessibilityIdentifier("lutty.finish.back")
                LuttyCloseButton(label: "Stay Here", detail: "Hides this button. Go › Style & Send opens the set again.",
                                 accessibilityIdentifier: "lutty.finish.back.dismiss", action: finish.leave)
            }
        }
    }
}
