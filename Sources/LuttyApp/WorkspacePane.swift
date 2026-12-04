import SwiftUI

struct LuttyWorkspaceSplit<Main: View, Inspector: View>: View {
    @Environment(\.guidedTutorials) private var tutorials
    let width: CGFloat
    let page: Page
    var inspectorTitle: String?
    var showsInspector = true
    @ViewBuilder let content: () -> Main
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if showsInspector {
                Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                inspectorPane
            }
        }
    }

    private var inspectorPane: some View {
        VStack(spacing: 0) {
            LuttyPaneMasthead(title: inspectorTitle ?? page.rawValue, page: page)
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.top, 11)
                .padding(.bottom, 8)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                .padding(.horizontal, LuttyTheme.paneInset)
            ScrollViewReader { proxy in
                if let tutorials {
                    inspectorScroll
                        .modifier(TutorialAutoScroll(tutorials: tutorials, area: .inspector, proxy: proxy))
                } else {
                    inspectorScroll
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: width)
        .background(LuttyTheme.inspector)
    }

    private var inspectorScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14, content: inspector)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LuttyTheme.paneInset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .tutorialViewport(.inspector)
    }
}

struct LuttyWorkspacePage<Content: View>: View {
    let title: String
    /// Scrolls the view with this id to the top whenever `scrollRevision` changes.
    var scrollTarget: String?
    var scrollRevision = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(title).font(LuttyTheme.titleFont).accessibilityAddTraits(.isHeader)
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(22)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: scrollRevision) {
                guard let scrollTarget else { return }
                withAnimation { proxy.scrollTo(scrollTarget, anchor: .top) }
            }
        }
    }
}
