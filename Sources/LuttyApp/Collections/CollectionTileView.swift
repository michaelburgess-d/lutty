import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// One picture tile in the Collections grid: 3:2 dark canvas, position number, own-look hint,
/// pin button, star badge, warning pill and native right-click menu.
@MainActor
struct CollectionTileView: View {
    let placement: CollectionPlacement
    let source: CollectionSource?
    let position: Int
    let totalCount: Int
    let isSelected: Bool
    let isCurrent: Bool
    let isGridFocused: Bool
    /// The side a dragged picture will land on, while one is over this tile.
    let dropEdge: HorizontalEdge?
    let thumbnail: CGImage?
    let isUpdating: Bool
    let problemBadge: String?
    let onClick: (NSEvent.ModifierFlags) -> Void
    let onDoubleClick: () -> Void
    let onTogglePin: () -> Void
    let onToggleLarge: () -> Void
    let onRepeat: () -> Void
    let onRemove: () -> Void
    let onMoveEarlier: () -> Void
    let onMoveLater: () -> Void
    let onRate: (Int) -> Void
    let onResetLooks: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    private var hasOwnLook: Bool {
        placement.look != nil || placement.collectionLook != nil
    }

    private var sourceName: String {
        source?.name ?? "Picture \(position)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
        VStack(alignment: .leading, spacing: 4) {
            pictureArea
            footerRow
        }
        .padding(5)
        .background {
            shape.fill(isSelected ? LuttyTheme.elevated : (hover.isHovered ? LuttyTheme.surface : LuttyTheme.panel))
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(LuttyTheme.accent, lineWidth: isCurrent ? 2 : 1.5)
            }
        }
        .luttyFocusRing(isCurrent && isGridFocused, cornerRadius: LuttyTheme.cardCornerRadius)
        .overlay(alignment: dropEdge == .trailing ? .trailing : .leading) {
            if let dropEdge {
                RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                    .fill(LuttyTheme.accent)
                    .frame(width: 2)
                    .padding(.vertical, 4)
                    .offset(x: dropEdge == .trailing ? 5 : -5)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover.isHovered = $0 }
        .onTapGesture(count: 2) { onDoubleClick() }
        .onTapGesture {
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            onClick(modifiers)
        }
        .luttyContextMenu { contextMenu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onClick([]) }
        .accessibilityAction(named: "Show Large") { onToggleLarge() }
        .accessibilityAction(named: "Move Earlier") { onMoveEarlier() }
        .accessibilityAction(named: "Move Later") { onMoveLater() }
        .accessibilityAction(named: placement.isPinned ? "Unpin" : "Pin") { onTogglePin() }
        .accessibilityAction(named: "Remove") { onRemove() }
        .accessibilityIdentifier("lutty.collections.tile.\(position)")
    }

    private var pictureArea: some View {
        let frameShape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return ZStack {
            frameShape.fill(LuttyTheme.canvas)
            if let thumbnail {
                Image(decorative: thumbnail, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    .padding(4)
            } else {
                Image(systemName: problemBadge == nil ? (source?.kind == .film ? "film" : "photo") : "exclamationmark.triangle")
                    .font(LuttyTheme.largeIconRegularFont)
                    .foregroundStyle(problemBadge == nil ? LuttyTheme.muted : LuttyTheme.warning)
                    .accessibilityHidden(true)
            }
        }
        .aspectRatio(3 / 2, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if let problemBadge {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                    Text(problemBadge)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background {
                    Capsule().fill(LuttyTheme.canvas.opacity(0.84))
                }
                .padding(6)
            }
        }
        .overlay(alignment: .topTrailing) {
            if placement.rating > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "star.fill")
                        .font(LuttyTheme.microFont)
                    Text("\(placement.rating)")
                        .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                }
                .foregroundStyle(placement.rating == 5 ? LuttyTheme.warning : Color.white.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background {
                    Capsule().fill(LuttyTheme.canvas.opacity(0.82))
                }
                .padding(6)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isUpdating {
                ProgressView()
                    .controlSize(.mini)
                    .padding(5)
                    .background {
                        Circle().fill(LuttyTheme.canvas.opacity(0.8))
                    }
                    .padding(6)
            }
        }
    }

    private var footerRow: some View {
        HStack(spacing: 6) {
            Text("\(position)")
                .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(isCurrent ? LuttyTheme.primary : LuttyTheme.secondary)
                .lineLimit(1)

            if hasOwnLook {
                Text("Own look")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
            }

            Text(sourceName)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if placement.isPinned || hover.isHovered || isSelected {
                Button(action: onTogglePin) {
                    Image(systemName: placement.isPinned ? "pin.fill" : "pin")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(placement.isPinned ? LuttyTheme.accent : LuttyTheme.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip(
                    placement.isPinned ? "Unpin Picture" : "Pin Picture",
                    detail: placement.isPinned
                        ? "Allows this picture to move when you reorder."
                        : "Holds this picture at position \(position) when you reorder others."
                )
                .accessibilityLabel(placement.isPinned ? "Unpin picture \(position)" : "Pin picture \(position)")
            }
        }
        .frame(height: 24)
        .padding(.horizontal, 3)
    }

    private var contextMenu: NSMenu {
        let menu = LuttyNativeMenu.menu(title: sourceName)
        LuttyNativeMenu.addItem(to: menu, title: "Show Large", symbol: "arrow.up.left.and.arrow.down.right") {
            onToggleLarge()
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: placement.isPinned ? "Unpin" : "Pin",
            symbol: placement.isPinned ? "pin.slash" : "pin"
        ) {
            onTogglePin()
        }
        LuttyNativeMenu.addSubmenu(to: menu, title: "Stars", symbol: "star") { submenu in
            LuttyNativeMenu.addItem(to: submenu, title: "No Stars", checked: placement.rating == 0) { onRate(0) }
            for stars in 1...5 {
                let title = stars == 1 ? "1 Star" : "\(stars) Stars"
                LuttyNativeMenu.addItem(to: submenu, title: title, checked: placement.rating == stars) { onRate(stars) }
            }
        }
        LuttyNativeMenu.addItem(to: menu, title: "Repeat Picture", symbol: "plus.square.on.square") {
            onRepeat()
        }
        if hasOwnLook {
            LuttyNativeMenu.addItem(to: menu, title: "Use the Shared Looks", symbol: "arrow.counterclockwise") {
                onResetLooks()
            }
        }
        LuttyNativeMenu.addSeparator(to: menu)
        if let url = source?.url, FileManager.default.fileExists(atPath: url.path) {
            LuttyNativeMenu.addItem(to: menu, title: "Show in Finder", symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        LuttyNativeMenu.addItem(to: menu, title: "Remove from Collection", symbol: "minus.circle") {
            onRemove()
        }
        return menu
    }

    private var spokenLabel: String {
        var parts = ["Picture \(position) of \(totalCount)", sourceName]
        if let frame = placement.frame {
            parts.append(FrameSearch.timecode(frame.seconds))
        }
        if placement.isPinned { parts.append("Pinned") }
        if placement.rating > 0 {
            parts.append(placement.rating == 1 ? "1 star" : "\(placement.rating) stars")
        }
        if hasOwnLook { parts.append("Own look") }
        if let problemBadge { parts.append(problemBadge) }
        return parts.joined(separator: ", ")
    }
}
