import AppKit
import LuttyCore
import SwiftUI

struct Filmstrip: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let media = workspace.visibleMedia
        let index = workspace.selection.flatMap { media.firstIndex(of: $0) }
        HStack(spacing: 5) {
            if media.count > 1 {
                arrow("Previous media", icon: "chevron.left", enabled: (index ?? 0) > 0) {
                    if let index, index > 0 { workspace.chooseMedia(media[index - 1], modifiers: []) }
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(media, id: \.self) { url in
                            tile(url).id(url)
                        }
                    }
                }
                .onChange(of: workspace.selection, initial: true) { _, selection in
                    if let selection { proxy.scrollTo(selection, anchor: .center) }
                }
            }
            .frame(height: 35)
            if media.count > 1 {
                arrow("Next media", icon: "chevron.right", enabled: (index ?? -1) + 1 < media.count) {
                    let next = (index ?? -1) + 1
                    if media.indices.contains(next) { workspace.chooseMedia(media[next], modifiers: []) }
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(height: PreviewLayout.filmstripHeight)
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

    private func tile(_ url: URL) -> some View {
        Button { workspace.chooseMedia(url, modifiers: NSEvent.modifierFlags) } label: {
            HStack(spacing: 6) {
                if let thumbnail = workspace.posters.images[url] {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable().scaledToFill().frame(width: 44, height: 27)
                        .clipped().clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                        .frame(width: 44, height: 27)
                }
                Text(workspace.mediaTitle(url)).font(.caption).lineLimit(1).frame(maxWidth: 112)
            }
            .padding(4)
            .background(workspace.mediaSelection.contains(url) ? Color.accentColor.opacity(0.28) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(workspace.mediaTitle(url))
        .accessibilityAddTraits(workspace.mediaSelection.contains(url) ? .isSelected : [])
        .optionTooltip(workspace.mediaTitle(url), detail: url.lastPathComponent)
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }
}
