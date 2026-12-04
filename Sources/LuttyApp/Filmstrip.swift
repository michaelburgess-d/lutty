import AppKit
import LuttyCore
import SwiftUI

struct Filmstrip: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let media = workspace.visibleMedia
        let index = workspace.selection.flatMap { media.firstIndex(of: $0) }
        // The gallery choice applies on every stage tab so the selector looks the same wherever it appears.
        let mode: PreviewGallery? = workspace.previewGallery
        GeometryReader { geometry in
            let compact = mode == .grid
            let rowCount = mode?.rowCount ?? (geometry.size.height >= 220 && media.count >= 4 ? 2 : 1)
            let rowSpacing: CGFloat = compact ? 4 : 7
            let gaps = CGFloat(rowCount - 1) * rowSpacing
            let innerHeight = max(1, geometry.size.height - 14)
            let rowHeight = max(1, min(164, (innerHeight - gaps) / CGFloat(rowCount)))
            let baselineHeight = compact ? min(164, innerHeight) : rowHeight
            let thumbnailHeight = max(1, baselineHeight - 26)
            let scale = mode?.thumbnailScale ?? 1
            let thumbnail = CGSize(width: min(208, max(101, 1.65 * thumbnailHeight)) * scale,
                                   height: thumbnailHeight * scale)
            let rows = Array(repeating: GridItem(.fixed(rowHeight), spacing: rowSpacing), count: rowCount)
            gallery(media, index: index, rows: rows, height: rowHeight * CGFloat(rowCount) + gaps,
                    thumbnail: thumbnail, compact: compact)
                .frame(maxHeight: .infinity)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1).allowsHitTesting(false)
        }
    }

    private func gallery(_ media: [URL], index: Int?, rows: [GridItem], height: CGFloat,
                         thumbnail: CGSize, compact: Bool) -> some View {
        HStack(spacing: 5) {
            galleryToggle
            if media.count > 1 {
                arrow("Previous media", icon: "chevron.left", enabled: (index ?? 0) > 0) {
                    if let index, index > 0 { workspace.chooseMedia(media[index - 1], modifiers: []) }
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHGrid(rows: rows, spacing: compact ? 4 : 8) {
                        ForEach(media, id: \.self) { url in
                            tile(url, size: thumbnail, compact: compact).id(url)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: workspace.selection, initial: true) { _, selection in
                    if let selection { proxy.scrollTo(selection, anchor: .center) }
                }
            }
            .frame(height: height)
            if media.count > 1 {
                arrow("Next media", icon: "chevron.right", enabled: (index ?? -1) + 1 < media.count) {
                    let next = (index ?? -1) + 1
                    if media.indices.contains(next) { workspace.chooseMedia(media[next], modifiers: []) }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .accessibilityLabel(compact ? "Media filmstrip, two rows" : "Media filmstrip")
    }

    private var galleryToggle: some View {
        let grid = workspace.previewGallery == .grid
        let title = grid ? "Show One Row" : "Show Two Rows"
        return LuttyIconButton(title: title, systemImage: grid ? "film" : "square.grid.2x2",
                               detail: "Choose one row of thumbnails or a compact two-row grid. Applies on every editing tab.") {
            workspace.previewGallery = grid ? .filmstrip : .grid
        }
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

    private func tile(_ url: URL, size: CGSize, compact: Bool) -> some View {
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
                .frame(width: size.width, height: size.height)
                .clipped()
                .overlay(alignment: .bottom) {
                    if compact {
                        Text(title).font(.system(size: 10)).lineLimit(1)
                            .padding(.horizontal, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.black.opacity(0.82))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                if !compact {
                    Text(title).font(LuttyTheme.secondaryFont).lineLimit(1)
                        .frame(width: size.width, alignment: .leading)
                }
            }
            .padding(compact ? 2 : 4)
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
