import Foundation
import SwiftUI

/// The inline Undo notice for destructive-but-undoable actions (UX-016, patterns UXP-7 and UXP-13): the action
/// commits immediately with no modal confirmation, and a transient banner — `"Replaced 3 layers — Undo"`,
/// `"Removed all text — Undo"` — offers the way back. Confirmation dialogs stay reserved for non-undoable
/// actions (Settings resets, permanent file deletions).
///
/// **Undo is the standard path.** The banner never touches `EditHistory` itself. Callers pass the app's one
/// undo entry point, `workspace.performHistory(.undo)` (`WorkspaceEditing.swift`), which routes to the current
/// tab's history and, for media edits, performs exactly one `EditHistory` undo — the same step as ⌘Z, the Edit
/// menu and the rail arrows. Show the notice only after a committed, undoable change, with copy naming what was
/// replaced or removed and its count.
///
/// **Lifetime.** `UndoNoticeCenter` holds at most one notice (a new one replaces the old), expires it after
/// `lifetime` (6 s, matching the preview tray's transient last-command notices), and dismisses it on Undo.
/// Expiry only hides the banner; the undo step itself remains in History. Not yet mounted: adopting waves show
/// notices from their commit points (style-stack replacement, remove-all-text) and host the banner near the
/// action with `undoNoticeBanner(_:)`.

/// One shown notice: what happened, and the standard undo that reverses it.
package struct UndoNotice: Identifiable {
    /// An optional secondary action shown beside Undo (for example "Open" after adding to a collection).
    package struct Action {
        package let title: String
        package let detail: String
        package let run: @MainActor () -> Void

        package init(title: String, detail: String, run: @escaping @MainActor () -> Void) {
            self.title = title
            self.detail = detail
            self.run = run
        }
    }

    package let id = UUID()
    /// Past-tense outcome with count, no trailing period: `"Replaced 3 layers"`, `"Removed all text"`.
    package let message: String
    package var systemImage: String?
    package var secondaryAction: Action?
    /// The standard one-step undo — pass `{ workspace.performHistory(.undo) }`.
    package let onUndo: () -> Void

    package init(
        message: String,
        systemImage: String? = nil,
        secondaryAction: Action? = nil,
        onUndo: @escaping () -> Void
    ) {
        self.message = message
        self.systemImage = systemImage
        self.secondaryAction = secondaryAction
        self.onUndo = onUndo
    }
}

/// Holds and expires the current `UndoNotice`. Main-actor and observable like the workspace's other transient
/// models (`PaletteJumpModel` uses the same expiry-task shape).
@MainActor
package final class UndoNoticeCenter: ObservableObject {
    @Published package private(set) var current: UndoNotice?
    /// How long a notice stays before it fades. Read at `show` time.
    package var lifetime: Duration = .seconds(6)

    private var expiry: Task<Void, Never>?

    /// Shows a notice, replacing any current one, and announces it for VoiceOver.
    package func show(
        _ message: String,
        systemImage: String? = nil,
        secondaryAction: UndoNotice.Action? = nil,
        onUndo: @escaping () -> Void
    ) {
        show(UndoNotice(message: message, systemImage: systemImage, secondaryAction: secondaryAction, onUndo: onUndo))
    }

    package func show(_ notice: UndoNotice) {
        current = notice
        expiry?.cancel()
        let wait = max(.zero, lifetime)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.current?.id == notice.id else { return }
            self.current = nil
            self.expiry = nil
        }
        luttyAnnounce("\(notice.message). Undo available.")
    }

    /// Dismisses the current notice and runs its standard undo. Safe when nothing is shown.
    package func undoCurrent() {
        guard let notice = current else { return }
        dismiss()
        notice.onUndo()
    }

    /// Dismisses the current notice and runs its secondary action, if present.
    package func runSecondary() {
        guard let notice = current, let action = notice.secondaryAction else { return }
        dismiss()
        action.run()
    }

    /// Hides the current notice without undoing. The undo step stays available in History.
    package func dismiss() {
        expiry?.cancel()
        expiry = nil
        current = nil
    }

    package init() {}
}

/// The banner itself: message, Undo, and an optional dismiss. Usable standalone with a host-owned `UndoNotice`,
/// or through `UndoNoticeCenter` via the `undoNoticeBanner(_:)` overlay, which supplies Undo/dismiss wiring.
/// Undo and dismiss keep at least a 24 pt hit target (UX-202; `LuttyButtonStyle` enforces 32 pt for Undo).
package struct UndoNoticeBanner: View {
    package let notice: UndoNotice
    /// Overrides `notice.onUndo` — the center host passes `undoCurrent` so Undo also dismisses. Nil runs the
    /// notice's own undo and leaves visibility to the host.
    package var onUndo: (() -> Void)?
    /// Overrides `notice.secondaryAction?.run` so the center host dismisses before running it.
    package var onSecondary: (() -> Void)?
    /// When given, shows a dismiss button. Standalone hosts clear their own notice state here.
    package var onDismiss: (() -> Void)?

    package var body: some View {
        HStack(spacing: 8) {
            if let systemImage = notice.systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            Text(notice.message)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let secondary = notice.secondaryAction {
                Button(secondary.title) {
                    if let onSecondary { onSecondary() } else { secondary.run() }
                }
                .buttonStyle(LuttyButtonStyle())
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .optionTooltip(secondary.title, detail: secondary.detail)
                .accessibilityLabel(secondary.title)
                .accessibilityHint(secondary.detail)
                .accessibilityIdentifier("lutty.undoNotice.secondary")
            }
            Button("Undo") {
                if let onUndo { onUndo() } else { notice.onUndo() }
            }
            .buttonStyle(LuttyButtonStyle())
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .accessibilityLabel("Undo")
            .accessibilityHint("Restore the state before: \(notice.message).")
            .accessibilityIdentifier("lutty.undoNotice.undo")
            if let onDismiss {
                LuttyCloseButton(
                    label: "Dismiss",
                    detail: "Hide this notice.",
                    accessibilityIdentifier: "lutty.undoNotice.dismiss",
                    action: onDismiss
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.raised)
                .overlay(
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .strokeBorder(LuttyTheme.divider)
                )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.undoNotice")
    }

    package init(
        notice: UndoNotice,
        onUndo: (() -> Void)? = nil,
        onSecondary: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.notice = notice
        self.onUndo = onUndo
        self.onSecondary = onSecondary
        self.onDismiss = onDismiss
    }
}

/// Hosts the center's current banner as an overlay, fading unless Reduce Motion is on. Padding keeps the
/// banner inside the host's edges; alignment is the host's choice (over the panel's action area by default).
package struct UndoNoticeHost: ViewModifier {
    @ObservedObject package var center: UndoNoticeCenter
    package var alignment: Alignment = .bottom

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package func body(content: Content) -> some View {
        content
            .overlay(alignment: alignment) {
                if let notice = center.current {
                    UndoNoticeBanner(
                        notice: notice,
                        onUndo: center.undoCurrent,
                        onSecondary: center.runSecondary,
                        onDismiss: center.dismiss
                    )
                        .frame(maxWidth: 480)
                        .padding(10)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: center.current?.id)
    }

    package init(center: UndoNoticeCenter, alignment: Alignment = .bottom) {
        self.center = center
        self.alignment = alignment
    }
}

extension View {
    /// Shows `center`'s Undo notices over this view. See `UndoNoticeCenter`.
    package func undoNoticeBanner(_ center: UndoNoticeCenter, alignment: Alignment = .bottom) -> some View {
        modifier(UndoNoticeHost(center: center, alignment: alignment))
    }
}
