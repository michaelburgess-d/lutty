import AppKit
import SwiftUI

// MARK: - Native AppKit Context Menu Builder & Presenter (IDEAS #4)

/// Builds native AppKit `NSMenu` hierarchies on right-click / Control-click so context menus and nested
/// submenus never flicker, collapse, or tear down when SwiftUI views re-render during playback, hover,
/// live capture preview, or thumbnail loading (`IDEAS #4`).
@MainActor
package enum LuttyNativeMenu {
    package static func menu(title: String = "") -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        return menu
    }

    @discardableResult
    package static func addItem(
        to menu: NSMenu,
        title: String,
        symbol: String? = nil,
        checked: Bool = false,
        enabled: Bool = true,
        toolTip: String? = nil,
        action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let handler = ActionHandler(action)
        let item = NSMenuItem(title: title, action: #selector(ActionHandler.run), keyEquivalent: "")
        item.target = handler
        item.representedObject = handler
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        item.toolTip = toolTip
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        menu.addItem(item)
        return item
    }

    package static func addSectionHeader(to menu: NSMenu, title: String) {
        menu.addItem(NSMenuItem.sectionHeader(title: title))
    }

    package static func addSeparator(to menu: NSMenu) {
        guard let last = menu.items.last, !last.isSeparatorItem else { return }
        menu.addItem(.separator())
    }

    package static func trimTrailingSeparators(in menu: NSMenu) {
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
    }

    @discardableResult
    package static func addSubmenu(
        to menu: NSMenu,
        title: String,
        symbol: String? = nil,
        enabled: Bool = true,
        toolTip: String? = nil,
        build: (NSMenu) -> Void
    ) -> NSMenuItem {
        let submenu = Self.menu(title: title)
        build(submenu)
        trimTrailingSeparators(in: submenu)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = enabled && !submenu.items.isEmpty
        item.toolTip = toolTip
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        item.submenu = submenu
        menu.addItem(item)
        return item
    }

    @MainActor
    package final class ActionHandler: NSObject {
        private let perform: @MainActor () -> Void
        package init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
        @objc package func run() { perform() }
    }
}

/// Transparent AppKit overlay that intercepts ONLY right-mouse-down and Control+left-mouse-down events
/// (passing all left clicks, drags, hovers, and scrolls straight through to SwiftUI) to present a stable,
/// snapshot-built `NSMenu` (`IDEAS #4`).
package struct LuttyNativeContextMenuOverlay: NSViewRepresentable {
    package var isEnabled: Bool = true
    package var hitTest: ((CGPoint, CGSize) -> Bool)? = nil
    package var onOpen: (@MainActor () -> Void)? = nil
    package let makeMenu: @MainActor () -> NSMenu?

    package init(
        isEnabled: Bool = true,
        hitTest: ((CGPoint, CGSize) -> Bool)? = nil,
        onOpen: (@MainActor () -> Void)? = nil,
        makeMenu: @escaping @MainActor () -> NSMenu?
    ) {
        self.isEnabled = isEnabled
        self.hitTest = hitTest
        self.onOpen = onOpen
        self.makeMenu = makeMenu
    }

    package func makeNSView(context: Context) -> ContextMenuSurface {
        let view = ContextMenuSurface()
        view.setAccessibilityElement(false)
        update(view)
        return view
    }

    package func updateNSView(_ nsView: ContextMenuSurface, context: Context) {
        update(nsView)
    }

    private func update(_ view: ContextMenuSurface) {
        view.isMenuEnabled = isEnabled
        view.customHitTest = hitTest
        view.onOpen = onOpen
        view.makeMenu = makeMenu
    }

    package final class ContextMenuSurface: NSView {
        package var isMenuEnabled = true
        package var customHitTest: ((CGPoint, CGSize) -> Bool)?
        package var onOpen: (@MainActor () -> Void)?
        package var makeMenu: (@MainActor () -> NSMenu?)?
        /// Prevents `super.rightMouseDown` / `super.mouseDown` from re-invoking `menu(for:)` for the
        /// exact same event after `presentContextMenu(for:)` already got `nil` or an empty menu.
        private var suppressedMenuEventNumber: Int?

        package override var isFlipped: Bool { true }

        package override func hitTest(_ point: NSPoint) -> NSView? {
            guard isMenuEnabled, let event = NSApp.currentEvent else { return nil }
            let isContextClick = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            guard isContextClick else { return nil }
            guard let hit = super.hitTest(point) else { return nil }
            if let customHitTest {
                let local = convert(point, from: superview)
                guard customHitTest(local, bounds.size) else { return nil }
            }
            return hit
        }

        package override func menu(for event: NSEvent) -> NSMenu? {
            guard isMenuEnabled, suppressedMenuEventNumber != event.eventNumber else { return nil }
            return buildMenu()
        }

        package override func rightMouseDown(with event: NSEvent) {
            if presentContextMenu(for: event) { return }
            suppressedMenuEventNumber = event.eventNumber
            defer { suppressedMenuEventNumber = nil }
            super.rightMouseDown(with: event)
        }

        package override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                if presentContextMenu(for: event) { return }
                suppressedMenuEventNumber = event.eventNumber
                defer { suppressedMenuEventNumber = nil }
                super.mouseDown(with: event)
                return
            }
            super.mouseDown(with: event)
        }

        private func buildMenu() -> NSMenu? {
            guard isMenuEnabled else { return nil }
            onOpen?()
            guard let menu = makeMenu?() else { return nil }
            LuttyNativeMenu.trimTrailingSeparators(in: menu)
            return menu.items.isEmpty ? nil : menu
        }

        private func presentContextMenu(for event: NSEvent) -> Bool {
            guard let menu = buildMenu(), !menu.items.isEmpty else { return false }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return true
        }
    }
}

extension View {
    /// Attaches a native AppKit `NSMenu` context menu built once on right-click / Control-click,
    /// immune to SwiftUI view re-renders while open (`IDEAS #4`).
    package func luttyContextMenu(
        isEnabled: Bool = true,
        hitTest: ((CGPoint, CGSize) -> Bool)? = nil,
        onOpen: (@MainActor () -> Void)? = nil,
        makeMenu: @escaping @MainActor () -> NSMenu?
    ) -> some View {
        overlay {
            LuttyNativeContextMenuOverlay(
                isEnabled: isEnabled,
                hitTest: hitTest,
                onOpen: onOpen,
                makeMenu: makeMenu
            )
            .accessibilityHidden(true)
        }
    }
}
