import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Reusable **Add to Collection** menu items shared by Media's selection bar, inspector,
/// context menus, menu bar and Find Frames.
@MainActor
struct CollectionAddMenuItems: View {
    @ObservedObject var collections: CollectionsController
    let onChooseExisting: (UUID) -> Void
    let onNewCollection: () -> Void

    var body: some View {
        let items = collections.recentCollections
        if !items.isEmpty {
            ForEach(items) { collection in
                Button("\(collection.name) (\(collection.placements.count))") {
                    onChooseExisting(collection.id)
                }
            }
            Divider()
        }
        Button("New Collection…", systemImage: "plus") {
            onNewCollection()
        }
    }
}

/// Full-width or compact **Add to Collection** trigger that becomes a direct button when the project
/// has no collections yet, and a recent-first menu once collections exist.
@MainActor
struct CollectionAddTrigger: View {
    @ObservedObject var collections: CollectionsController
    let title: String
    let emptyTitle: String
    let detail: String
    var fillsWidth: Bool = false
    var disabledReason: String? = nil
    var identifier: String = "lutty.collections.addMenu"
    let onChooseExisting: (UUID) -> Void
    let onNewCollection: () -> Void

    var body: some View {
        let items = collections.recentCollections
        if items.isEmpty {
            Button(action: onNewCollection) {
                HStack(spacing: 6) {
                    Image(systemName: "square.stack")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(emptyTitle)
                        .font(LuttyTheme.secondaryFont)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if fillsWidth { Spacer(minLength: 0) }
                }
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 9)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: LuttyTheme.formControlHeight)
                .background { LuttyTheme.optionSurface(selected: false) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .luttyDisabled(reason: disabledReason, title: emptyTitle)
            .optionTooltip(emptyTitle, detail: disabledReason ?? detail)
            .accessibilityLabel(emptyTitle)
            .accessibilityIdentifier(identifier)
        } else {
            LuttyTitleMenu(
                title,
                systemImage: "square.stack",
                fillsWidth: fillsWidth,
                detail: detail,
                accessibilityLabel: title,
                disabledReason: disabledReason
            ) {
                CollectionAddMenuItems(
                    collections: collections,
                    onChooseExisting: onChooseExisting,
                    onNewCollection: onNewCollection
                )
            }
            .accessibilityIdentifier(identifier)
        }
    }
}

/// Native AppKit submenu helper for `CanonicalMediaThumbnailMenu`.
@MainActor
enum CollectionAddNativeMenu {
    static func addSubmenu(
        to menu: NSMenu,
        workspace: Workspace,
        files: [URL],
        enabled: Bool
    ) {
        guard workspace.supportsCollections else { return }
        let collections = workspace.collections
        let items = collections.recentCollections
        if items.isEmpty {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Add to New Collection…",
                symbol: "square.stack",
                enabled: enabled && !files.isEmpty,
                toolTip: files.count > 1
                    ? "Start a collection with these \(files.count) files."
                    : "Start a collection with this file."
            ) {
                collections.promptNewCollection(pendingMedia: files)
            }
        } else {
            LuttyNativeMenu.addSubmenu(
                to: menu,
                title: "Add to Collection",
                symbol: "square.stack",
                enabled: enabled && !files.isEmpty,
                toolTip: "Add to an existing collection or start a new one."
            ) { submenu in
                for item in items {
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: "\(item.name) (\(item.placements.count))",
                        symbol: "square.stack"
                    ) {
                        collections.addFromMedia(files: files, to: item.id)
                    }
                }
                LuttyNativeMenu.addSeparator(to: submenu)
                LuttyNativeMenu.addItem(to: submenu, title: "New Collection…", symbol: "plus") {
                    collections.promptNewCollection(pendingMedia: files)
                }
            }
        }
    }
}
