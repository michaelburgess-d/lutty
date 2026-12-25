import LuttyAppServices
import LuttyCamera
import LuttyDesignSystem
import LuttyFoundation
import SwiftUI

/// Small pictures of the card, fetched as they scroll into view.
@MainActor
final class DeskTileStore {
    final class Tile: ObservableObject {
        @Published fileprivate(set) var image: CGImage?
        @Published fileprivate(set) var hasFailed = false
        fileprivate var task: Task<Void, Never>?
    }

    var load: (@MainActor (RollItem) async -> Data?)?
    var loaded: ((RollItem.ID) -> Void)?
    private var tiles: [RollItem.ID: Tile] = [:]

    func tile(_ id: RollItem.ID) -> Tile {
        if let tile = tiles[id] { return tile }
        let tile = Tile()
        tiles[id] = tile
        return tile
    }

    func image(for id: RollItem.ID) -> CGImage? { tiles[id]?.image }

    func show(_ item: RollItem) {
        let tile = tile(item.id)
        guard tile.image == nil, tile.task == nil, let load else { return }
        tile.task = Task {
            let data = await load(item)
            let image = await Task.detached(priority: .userInitiated) { data.flatMap { DeskPictures.tile($0) } }.value
            tile.task = nil
            guard !Task.isCancelled else { return }
            tile.image = image
            tile.hasFailed = image == nil
            if image != nil { loaded?(item.id) }
        }
    }

    /// A tile that scrolled away before its picture arrived lets the ones in view go first.
    func hide(_ item: RollItem) {
        guard let tile = tiles[item.id], tile.image == nil else { return }
        tile.task?.cancel()
        tile.task = nil
    }

    func clear() {
        tiles.values.forEach { $0.task?.cancel() }
        tiles = [:]
    }
}

/// One picture in the filmstrip.
struct DeskFilmTile: View {
    static let size = CGSize(width: 72, height: 48)

    let item: RollItem
    let mark: MediaMark
    var showsCameraStars = true
    /// More than one for a burst that is shown as its best picture.
    let count: Int
    let isCurrent: Bool
    /// In a Shift selection.
    let isSelected: Bool
    let isDone: Bool
    let store: DeskTileStore
    @ObservedObject var tile: DeskTileStore.Tile
    let click: (NSEvent.ModifierFlags) -> Void
    let openBurst: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        Button(action: press) { picture }
            .buttonStyle(.plain)
            .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
            .onHover { hover.isHovered = $0 }
            .onAppear { store.show(item) }
            .onDisappear { store.hide(item) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenName)
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { click([]) }
            .accessibilityAction(named: mark == .pick ? "Clear Stars" : "Five Stars") { click(.command) }
            .accessibilityActions { if count > 1 { Button("Show the Burst", action: openBurst) } }
            .accessibilityIdentifier("lutty.camera.tile.\(item.name)")
    }

    /// Space on a focused tile switches its stars, as Space does for the picture in view.
    private func press() {
        let event = NSApp.currentEvent
        let isKey = event?.type == .keyDown || event?.type == .keyUp
        click(isKey ? .command : event?.modifierFlags ?? [])
    }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
        return ZStack {
            shape.fill(LuttyTheme.surface)
            if let image = tile.image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .opacity((isDone || mark == .reject) && !isCurrent ? 0.55 : 1)
            } else {
                Image(systemName: item.kind == .clip ? "video" : "photo")
                    .font(LuttyTheme.iconSmallFont)
                    .foregroundStyle(LuttyTheme.muted)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .overlay(alignment: .bottom) { badges }
        .overlay(alignment: .topLeading) {
            if mark != .unmarked {
                Image(systemName: mark == .pick ? "star.circle.fill" : "xmark.circle.fill")
                    .font(LuttyTheme.iconSmallFont.weight(.semibold))
                    .foregroundStyle(mark == .pick ? LuttyTheme.accentInk : .white, mark == .pick ? LuttyTheme.accent : .black.opacity(0.6))
                    .padding(3)
            }
        }
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                HStack(spacing: 2) {
                    Image(systemName: "square.stack")
                    Text("\(count)").monospacedDigit()
                }
                .font(LuttyTheme.microFont)
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                .padding(3)
            }
        }
        .clipShape(shape)
        .overlay {
            if isCurrent {
                shape.strokeBorder(LuttyTheme.accent, lineWidth: 2.5)
            } else if isSelected {
                shape.strokeBorder(LuttyTheme.accent, lineWidth: 1.5)
            } else if hover.isHovered {
                shape.fill(LuttyTheme.primary.opacity(0.10))
            }
        }
        .contentShape(Rectangle())
    }

    private var hasCameraStars: Bool { showsCameraStars && mark == .unmarked && (1...4).contains(item.rating) }

    @ViewBuilder private var badges: some View {
        if hasCameraStars || item.kind == .clip || isDone {
            HStack(spacing: 3) {
                if hasCameraStars { Text("★\(item.rating)").monospacedDigit() }
                if item.kind == .clip { Image(systemName: "video.fill") }
                Spacer(minLength: 0)
                if isDone { Image(systemName: "checkmark") }
            }
            .font(LuttyTheme.microFont)
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.black.opacity(0.55))
        }
    }

    private var spokenName: String {
        var parts = [item.kind == .clip ? "Clip \(item.name)" : item.name]
        if mark == .pick { parts.append("five stars") }
        if mark == .reject { parts.append("rejected") }
        if hasCameraStars { parts.append("\(item.rating) stars") }
        if count > 1 { parts.append("best of a burst of \(count)") }
        if isSelected { parts.append("selected") }
        if isDone { parts.append("already delivered") }
        return parts.joined(separator: ", ")
    }
}

/// One look on the current photo.
struct DeskLookTile: View {
    static let size = CGSize(width: 84, height: 56)

    let look: DeskLook
    /// The look the last visit ended with.
    let isLast: Bool
    let isSelected: Bool
    let photo: StyleThumbnailRenderer.Photo?
    let renderer: StyleThumbnailRenderer
    /// The key that goes to this look from the chosen one.
    var key: ControlKey?
    let click: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @StateObject private var image = ValueBox<CGImage?>(nil)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        Button(action: click) {
            VStack(spacing: 4) {
                ZStack {
                    shape.fill(LuttyTheme.surface)
                    if let image = image.value {
                        Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: Self.size.width, height: Self.size.height)
                    }
                }
                .frame(width: Self.size.width, height: Self.size.height)
                .overlay(alignment: .topLeading) {
                    if isLast {
                        Text("Last").font(LuttyTheme.microFont.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                            .padding(5)
                    }
                }
                .clipShape(shape)
                .overlay {
                    if isSelected {
                        shape.strokeBorder(LuttyTheme.accent, lineWidth: 2.5)
                    } else if hover.isHovered {
                        shape.fill(LuttyTheme.primary.opacity(0.10))
                    }
                }
                Text(look.title)
                    .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .frame(width: Self.size.width)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .onHover { hover.isHovered = $0 }
        .task(id: photo?.revision) {
            guard let photo else { return }
            if let drawn = await renderer.image(for: look.cube, generation: 0, photo: photo) { image.value = drawn }
        }
        .optionTooltip(look.title, detail: look.cube == nil ? "The picture as the camera made it." : "The look goes on every picture you send or style.", key: key)
        .accessibilityLabel(isLast ? "\(look.title), last used" : look.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("lutty.camera.look.\(look.id)")
    }
}
