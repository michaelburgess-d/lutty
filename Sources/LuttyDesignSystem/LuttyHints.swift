import LuttyCore
import SwiftUI

/// Short reminders of what the mouse and keys do where the pointer rests, for the status bar. Only the small view that
/// shows the hint watches this store, so moving the pointer redraws nothing else.
@MainActor
package final class LuttyHintStore: ObservableObject {
    package static let shared = LuttyHintStore()

    @Published package private(set) var hint: String?
    private var hints = HoverHints()
    private var pending: Task<Void, Never>?

    /// Passing nil leaves the region.
    package func hover(_ id: String, _ text: String?) {
        if let text { hints.enter(id, text) } else { hints.leave(id) }
        guard pending == nil else { return }
        // Wait for the pointer to rest, so crossing a panel doesn't make the words flicker.
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            self.pending = nil
            if self.hint != self.hints.current { self.hint = self.hints.current }
        }
    }
}

private struct LuttyHintRegion: ViewModifier {
    let id: String
    let text: () -> String?

    func body(content: Content) -> some View {
        content
            .onHover { LuttyHintStore.shared.hover(id, $0 ? text() : nil) }
            .onDisappear { LuttyHintStore.shared.hover(id, nil) }
    }
}

extension View {
    /// Shows `text` in the status bar while the pointer rests here. Use it on whole regions, such as the timeline;
    /// controls keep their tooltips. `text` is read when the pointer arrives, so it can name the person's own keys.
    package func luttyHint(_ id: String, _ text: @escaping () -> String?) -> some View {
        modifier(LuttyHintRegion(id: id, text: text))
    }
}
