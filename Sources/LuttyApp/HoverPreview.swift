import Foundation
import SwiftUI

/// The shared hover and keyboard-focus preview scheduler (UX-016 foundation, pattern UXP-13): hovering or
/// focusing a Style tile, an Add Text tile or a Unify template previews it on the current frame after a short
/// delay, and leaving, pressing Escape or committing cancels it. This generalises the Styles-only logic in
/// `Workspace.scheduleStylePreview` / `endStylePreview` / `cancelStylePreview` without changing it — Styles
/// keeps its own path until its wave adopts this type.
///
/// **Side-effect-free by construction.** The scheduler holds no workspace, grade or player reference: it only
/// publishes which `Preview` value is active. It therefore cannot write undo steps or Automation steps, and
/// cannot move the playhead or the selection. Subscribers keep that guarantee by applying `active` to a copy of
/// the edit at render time only, through the same renderer as export — the existing model is
/// `Workspace.applyHoverStyle(to:)`, which auditions the hovered style over the committed stack in a throwaway
/// `Grade` for the viewer frame. Never commit from `active`; clicking still commits through the normal action.
///
/// **Delay.** With no fixed delay, each `schedule` reads `LuttySettings.shared.stylePreviewDelay`
/// (`editing.stylePreviewDelay`, 0.5 s by default, clamped 0–2 s in Settings) at schedule time, exactly as
/// `scheduleStylePreview` does, so the one Settings control governs every surface.
///
/// **Cancellation points** mirror the existing style preview: pointer exit or focus leave ends that one item
/// (`end(_:)`), view disappearance ends its item, and Escape, commit, tab or file change cancel everything
/// (`cancel()` — wire Escape from the shortcut router and commit from the tile's own action in adopting waves).
/// A generation counter plus a pending-value check drops any timer that fires late, and an optional
/// `isStillValid` gate re-checks caller context (tab, selection) at fire time, as `scheduleStylePreview`
/// re-checks its page and selection before showing the preview.
@MainActor
final class HoverPreviewScheduler<Preview: Equatable>: ObservableObject {
    /// The preview to render now, or nil. Render it preview-only; never commit it.
    @Published private(set) var active: Preview?
    /// The preview waiting out its delay, for callers that style a pending tile. Nil once fired or cancelled.
    @Published private(set) var pending: Preview?
    /// Called only when `active` actually changes, for redraw hooks such as the viewer's.
    var onActiveChanged: ((Preview?) -> Void)?

    private let fixedDelay: Duration?
    private var task: Task<Void, Never>?
    private var generation = 0

    /// - Parameter delay: A fixed hover delay, or nil to read `editing.stylePreviewDelay` on every schedule.
    init(delay: Duration? = nil) {
        fixedDelay = delay
    }

    /// Starts the delay for `preview`, replacing any pending preview. Fires only if this schedule is still the
    /// latest, the pending value is unchanged, and `isStillValid` (when given) still holds at fire time.
    func schedule(_ preview: Preview, isStillValid: (() -> Bool)? = nil) {
        task?.cancel()
        generation += 1
        let scheduledGeneration = generation
        pending = preview
        let wait = max(.zero, fixedDelay ?? .seconds(LuttySettings.shared.stylePreviewDelay))
        task = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled, self.generation == scheduledGeneration,
                  self.pending == preview, isStillValid?() ?? true else { return }
            self.pending = nil
            self.task = nil
            self.setActive(preview)
        }
    }

    /// Ends `preview` if it is the pending or active one (pointer exit, focus leave, disappearance).
    /// Other items' previews are untouched, matching `endStylePreview`.
    func end(_ preview: Preview) {
        if pending == preview || active == preview { cancel() }
    }

    /// Cancels any pending timer and clears the active preview. The Escape, commit, tab-change and
    /// file-change path; safe to call when idle.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        pending = nil
        setActive(nil)
    }

    private func setActive(_ preview: Preview?) {
        guard active != preview else { return }
        active = preview
        onActiveChanged?(preview)
    }
}

/// Pointer wiring for `HoverPreviewScheduler`: hover schedules, exit and disappearance end. Keyboard focus is
/// deliberately not claimed here — tiles own their focus state (for example `StyleTile` is `.focusable`), so a
/// focus-adopting caller calls `schedule` / `end` from its own focus change with the same semantics.
struct HoverPreviewModifier<Preview: Equatable>: ViewModifier {
    @ObservedObject var scheduler: HoverPreviewScheduler<Preview>
    let item: Preview
    var isStillValid: (() -> Bool)?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside {
                    scheduler.schedule(item, isStillValid: isStillValid)
                } else {
                    scheduler.end(item)
                }
            }
            .onDisappear { scheduler.end(item) }
    }
}

extension View {
    /// Previews `item` through `scheduler` while the pointer is over this view. See `HoverPreviewScheduler`
    /// for the side-effect-free contract subscribers must keep.
    func hoverPreview<Preview: Equatable>(_ scheduler: HoverPreviewScheduler<Preview>, item: Preview,
                                          isStillValid: (() -> Bool)? = nil) -> some View {
        modifier(HoverPreviewModifier(scheduler: scheduler, item: item, isStillValid: isStillValid))
    }
}
