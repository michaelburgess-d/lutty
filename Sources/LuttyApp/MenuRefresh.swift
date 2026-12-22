import AppKit
import Combine

/// Redraws the menu commands when `Workspace` changes, except while the pointer is dragging a slider. No menu can
/// open during a drag, and building the File menu reads the whole export scope. The drag's end redraws them once.
/// Undo and Redo observe `Workspace` directly.
@MainActor
final class MenuRefresh: ObservableObject {
    private weak var workspace: Workspace?
    private var subscription: AnyCancellable?
    private var pending = false

    init(workspace: Workspace) {
        self.workspace = workspace
        subscription = workspace.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.workspaceWillChange() }
        }
    }

    func sliderEnded() {
        guard pending else { return }
        pending = false
        objectWillChange.send()
    }

    private func workspaceWillChange() {
        // The button check keeps a slider that never reports its end from holding the menus back.
        if workspace?.sliderGesture != nil, NSEvent.pressedMouseButtons & 1 != 0 {
            pending = true
        } else {
            pending = false
            objectWillChange.send()
        }
    }
}
