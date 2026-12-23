import AppKit
import LuttyCore
import SwiftUI

/// The key that does what a control does: for its tooltip, its spoken hint and its badge in the shortcut guide.
package struct ControlKey: Hashable, Sendable {
    /// What the guide calls it: a `KeyCommand`'s id, or the name of a key on a screen with keys of its own.
    package let id: String
    private let action: ShortcutAction?
    /// The key itself, or for a command with several, the one to show when it has it.
    package let chord: ShortcutChord?
    /// Several keys in one, such as "1–9".
    private var span: String?

    package init(id: String, chord: ShortcutChord?) {
        self.id = id
        self.chord = chord
        action = nil
    }

    private init(action: ShortcutAction, chord: ShortcutChord?) {
        id = KeyCommand.action(action).id
        self.action = action
        self.chord = chord
    }

    package static func action(_ action: ShortcutAction, _ preferred: ShortcutChord? = nil) -> Self {
        .init(action: action, chord: preferred)
    }

    /// `chord` picks one key of several, such as the 2 that chooses the second layout.
    package static func fixed(_ key: FixedKey, _ chord: ShortcutChord? = nil) -> Self {
        var control = Self(id: KeyCommand.fixed(key).id, chord: chord ?? key.chords.first)
        if chord == nil { control.span = key.digitSpan }
        return control
    }

    /// The key as it is set now. Nil: it has none.
    @MainActor package var display: String? {
        guard let action else { return span ?? chord?.display }
        let bindings = LuttyDesignPreferences.shared.shortcutBindings(for: action)
        return (chord.flatMap { bindings.contains($0) ? $0 : nil } ?? bindings.first)?.display
    }

    /// The key as the guide lists it on this screen. Nil: it does nothing here, or another command has it.
    fileprivate func badge(in listed: [String: [ShortcutGuide.Key]]) -> (text: String, works: Bool)? {
        guard let keys = listed[id], let first = keys.first else { return nil }
        if let span { return (span, first.unavailable == nil) }
        let key = keys.first { $0.chord == chord } ?? first
        // A control for one part of a command, such as the second layout, must not show another part's key.
        guard key.chord == chord || chord == nil || action != nil else { return nil }
        return (key.chord.display, key.unavailable == nil)
    }
}

/// Sits behind a control and knows its keys. The tooltip points at it, and so does the guide's badge.
final class ShortcutAnchorView: NSView {
    private(set) var keys: [ControlKey] = []
    private(set) var isControlEnabled = true

    func update(keys: [ControlKey], enabled: Bool) {
        isControlEnabled = enabled
        guard keys != self.keys else { return }
        self.keys = keys
        if keys.isEmpty { ShortcutAnchors.views.remove(self) } else { ShortcutAnchors.views.add(self) }
    }
}

/// Every control on screen that has a key. Nothing reads this until the guide opens or a disabled control is hovered.
@MainActor
enum ShortcutAnchors {
    static let views = NSHashTable<ShortcutAnchorView>.weakObjects()

    /// The keys of the one control inside `view`. Empty when there are several, since the keys would name only one.
    static func onlyKeys(inside view: NSView) -> [ControlKey] {
        guard let window = view.window else { return [] }
        let area = view.convert(view.bounds, to: nil).insetBy(dx: -1, dy: -1)
        let inside = views.allObjects.filter {
            $0.window === window && !$0.bounds.isEmpty && area.contains($0.convert($0.bounds, to: nil))
        }
        return inside.count == 1 ? inside[0].keys : []
    }
}

/// Draws a key on every control that has one, in one window over the project's window. Clicks go through it.
@MainActor
package final class ShortcutBadgeWindow {
    private struct Badge: Identifiable, Equatable {
        let id: Int
        let text: String
        let frame: CGRect
        let dimmed: Bool
    }

    private struct Layer: View {
        let badges: [Badge]

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(badges) { badge in
                    LuttyKeyCap(badge.text, dimmed: badge.dimmed)
                        .shadow(color: .black.opacity(0.4), radius: 1.5, y: 0.5)
                        .offset(x: badge.frame.minX, y: badge.frame.minY)
                }
            }
            .preferredColorScheme(.dark)
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }

    private weak var owner: NSWindow?
    private var panel: NSPanel?
    private var content: NSHostingView<Layer>?
    private var drawn: [Badge] = []
    private var listed: [String: [ShortcutGuide.Key]] = [:]
    private var covered: () -> CGRect? = { nil }
    private var watch: Task<Void, Never>?

    package init() {}

    /// - Parameter covered: The part of the window the guide's panel hides, in window coordinates.
    package func show(_ guide: ShortcutGuide, in owner: NSWindow, covered: @escaping () -> CGRect?) {
        if self.owner !== owner { hide() }
        self.owner = owner
        self.covered = covered
        listed = Dictionary(grouping: guide.rows.flatMap(\.keys), by: \.id)
        redraw()
        guard watch == nil else { return }
        // Scrolling, opening a section and resizing move controls without telling anyone. Looking is cheap, and a badge
        // is drawn again only when something has moved.
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                self?.redraw()
            }
        }
    }

    /// The commands of the controls at a point in `window`.
    package static func commands(at point: CGPoint, in window: NSWindow) -> [String] {
        ShortcutAnchors.views.allObjects.filter {
            $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.visibleRect, to: nil).contains(point)
        }.flatMap { $0.keys.map(\.id) }
    }

    package func hide() {
        watch?.cancel()
        watch = nil
        drawn = []
        content = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panel = nil
    }

    private func redraw() {
        guard let owner else { return hide() }
        let badges = badges(in: owner)
        let isNew = panel == nil
        guard isNew || badges != drawn || panel?.frame != owner.frame else { return }
        drawn = badges
        let layer = Layer(badges: badges)
        if let panel, let content {
            content.rootView = layer
            if panel.frame != owner.frame { panel.setFrame(owner.frame, display: true) }
            return
        }
        let panel = NSPanel(contentRect: owner.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let content = NSHostingView(rootView: layer)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        // It stays with the project's window, which may be behind another app's.
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // Each control's hint already says its key.
        panel.setAccessibilityElement(false)
        panel.contentView = content
        panel.setFrame(owner.frame, display: true)
        owner.addChildWindow(panel, ordered: .above)
        self.panel = panel
        self.content = content
    }

    private func badges(in owner: NSWindow) -> [Badge] {
        let height = owner.frame.height
        func flipped(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
        }
        let panel = covered()
        var found: [(control: KeyBadgeLayout.Control, text: String, dimmed: Bool)] = []
        for view in ShortcutAnchors.views.allObjects where view.window === owner && !view.isHiddenOrHasHiddenAncestor {
            let (whole, visible) = (view.bounds, view.visibleRect)
            // Half scrolled out of view is out of view.
            guard whole.width > 1, whole.height > 1, visible.width * visible.height >= whole.width * whole.height * 0.6 else { continue }
            let frame = view.convert(whole, to: nil)
            if let panel, panel.contains(CGPoint(x: frame.midX, y: frame.midY)) { continue }
            let keys = view.keys.compactMap { $0.badge(in: listed) }
            guard !keys.isEmpty else { continue }
            let text = keys.map(\.text).joined(separator: " ")
            found.append((.init(command: view.keys.map(\.id).joined(separator: " "), frame: flipped(frame), badge: LuttyKeyCap.size(text)),
                          text, !view.isControlEnabled || !keys.contains(where: \.works)))
        }
        // The registry has no order of its own, and the layout must come out the same each time.
        found.sort { ($0.control.frame.minY, $0.control.frame.minX, $0.text) < ($1.control.frame.minY, $1.control.frame.minX, $1.text) }
        let window = CGRect(origin: .zero, size: owner.frame.size).insetBy(dx: 2, dy: 2)
        let frames = KeyBadgeLayout.frames(for: found.map(\.control), in: window, avoiding: panel.map {
            // The panel's own margin is empty, so the keys of controls beside it may reach over its edge.
            [flipped($0).insetBy(dx: 12, dy: 8)]
        } ?? [])
        return zip(found, frames).enumerated().compactMap { index, item in
            item.1.map { Badge(id: index, text: item.0.text, frame: $0, dimmed: item.0.dimmed) }
        }
    }
}
