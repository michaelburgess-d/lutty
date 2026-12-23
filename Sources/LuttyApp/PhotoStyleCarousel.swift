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
                LuttyIconButton(
                    title: "Open Styles",
                    systemImage: "arrow.up.right",
                    detail: "Open the style library and layers.",
                    shortcut: .stylesTab
                ) {
                    workspace.page = .looks
                }
            }
            .padding(.horizontal, 12)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    StyleTile(title: "Original", look: nil, workspace: workspace, photo: photo, pictureHeight: 56)
                        .frame(width: StyleTile.carouselWidth)
                    let styles = workspace.stockStyles + workspace.looks
                    let repeated = workspace.repeatedStyleTitles
                    ForEach(styles) { look in
                        StyleTile(title: look.title, look: look, workspace: workspace, photo: photo,
                                  qualifier: workspace.styleKindQualifier(look, repeated: repeated),
                                  pictureHeight: 56)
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
