import LuttyCore
import SwiftUI

struct PhotoStyleCarousel: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let photo = workspace.stillImage.map {
            StyleThumbnailRenderer.Photo(revision: workspace.frameRevision, image: $0, input: workspace.stillInput)
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Preview Styles").font(LuttyTheme.sectionFont)
                Spacer()
                Button {
                    workspace.page = .looks
                } label: {
                    Image(systemName: "arrow.up.right").frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Styles")
                .optionTooltip("Open Styles", detail: "Open the style library and layers.")
            }
            .padding(.horizontal, 12)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    StyleTile(title: "Original", look: nil, workspace: workspace, photo: photo)
                        .frame(width: StyleTile.carouselWidth)
                    let styles = workspace.stockStyles + workspace.looks
                    let repeated = EditorLabels.repeatedTitles(styles.map(\.title))
                    ForEach(styles) { look in
                        StyleTile(title: look.title, look: look, workspace: workspace, photo: photo,
                                  qualifier: workspace.styleKindQualifier(look, repeated: repeated))
                            .frame(width: StyleTile.carouselWidth)
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.never)
            .accessibilityLabel("Photo style carousel")
        }
        .padding(.vertical, 6)
        .background(LuttyTheme.rail)
    }
}
