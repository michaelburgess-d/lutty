import AppKit
import LuttyCore
import SwiftUI

struct Filmstrip: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let media = workspace.visibleMedia
        let index = workspace.selection.flatMap { media.firstIndex(of: $0) }
        GeometryReader { geometry in
            if workspace.page == .media && workspace.previewGallery == .grid {
                grid(media)
            } else {
                let rowCount = geometry.size.height >= 220 && media.count >= 4 ? 2 : 1
                let rowHeight = min(164, (geometry.size.height - 14 - CGFloat(rowCount - 1) * 7) / CGFloat(rowCount))
                gallery(media, index: index, rowCount: rowCount, rowHeight: rowHeight)
                    .frame(maxHeight: .infinity)
            }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1).allowsHitTesting(false)
        }
    }

    private func gallery(_ media: [URL], index: Int?, rowCount: Int, rowHeight: CGFloat) -> some View {
        HStack(spacing: 5) {
            if workspace.page == .media { galleryToggle }
            if media.count > 1 {
                arrow("Previous media", icon: "chevron.left", enabled: (index ?? 0) > 0) {
                    if let index, index > 0 { workspace.chooseMedia(media[index - 1], modifiers: []) }
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(max(1, rowHeight)), spacing: 7), count: rowCount),
                              spacing: 8) {
                        ForEach(media, id: \.self) { url in
                            tile(url, height: rowHeight).id(url)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: workspace.selection, initial: true) { _, selection in
                    if let selection { proxy.scrollTo(selection, anchor: .center) }
                }
            }
            .frame(height: max(1, rowHeight * CGFloat(rowCount) + CGFloat(rowCount - 1) * 7))
            if media.count > 1 {
                arrow("Next media", icon: "chevron.right", enabled: (index ?? -1) + 1 < media.count) {
                    let next = (index ?? -1) + 1
                    if media.indices.contains(next) { workspace.chooseMedia(media[next], modifiers: []) }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .accessibilityLabel("Media filmstrip")
    }

    private var galleryToggle: some View {
        let grid = workspace.previewGallery == .grid
        let title = grid ? "Show Filmstrip" : "Show Media Grid"
        return LuttyIconButton(title: title, systemImage: grid ? "film" : "square.grid.2x2") {
            workspace.previewGallery = grid ? .filmstrip : .grid
        }
    }

    private func grid(_ media: [URL]) -> some View {
        HStack(alignment: .top, spacing: 9) {
            galleryToggle
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                        ForEach(media, id: \.self) { url in
                            tile(url, height: 76, thumbnailWidth: 101).id(url)
                        }
                    }
                    .padding(.trailing, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: workspace.selection, initial: true) { _, selection in
                    if let selection { proxy.scrollTo(selection) }
                }
                .accessibilityLabel("Media grid")
            }
        }
        .padding(9)
    }

    private func arrow(_ title: String, icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 21, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: "Select and scroll to the adjacent item in the filmstrip.")
    }

    private func tile(_ url: URL, height: CGFloat, thumbnailWidth: CGFloat? = nil) -> some View {
        let thumbnailHeight = max(1, height - 26)
        let width = thumbnailWidth ?? min(208, max(101, 1.65 * thumbnailHeight))
        let title = workspace.mediaTitle(url)
        let selected = workspace.mediaSelection.contains(url)
        return Button { workspace.chooseMedia(url, modifiers: NSEvent.modifierFlags) } label: {
            VStack(alignment: .leading, spacing: 3) {
                ZStack {
                    Color.black
                    if let thumbnail = workspace.posters.images[url] {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                    }
                }
                .frame(width: width, height: thumbnailHeight)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(title).font(LuttyTheme.secondaryFont).lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }
            .padding(4)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(title, detail: url.lastPathComponent)
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }
}
