import SwiftUI

/// Space the shared tray takes at the bottom of the left-hand column. `WorkspaceView` sets it and draws the one
/// tray instance there; the first `LuttyWorkspaceSplit` below it leaves that space empty under its content, and
/// clears the value so a nested split does not reserve it twice.
private struct WorkspaceTrayInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

/// Height of the Media tab's photo style carousel, which sits at the bottom of the stage directly above the tray.
private struct WorkspaceStyleShelfKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

/// Whether the tabs draw their inspector: off when the person hides it (`LayoutPreferences.inspector`) or the
/// preview is full screen. `WorkspaceView` sets it, so the full pages, which build their own split, follow it too.
private struct WorkspaceShowsInspectorKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var workspaceShowsInspector: Bool {
        get { self[WorkspaceShowsInspectorKey.self] }
        set { self[WorkspaceShowsInspectorKey.self] = newValue }
    }

    var workspaceTrayInset: CGFloat {
        get { self[WorkspaceTrayInsetKey.self] }
        set { self[WorkspaceTrayInsetKey.self] = newValue }
    }

    var workspaceStyleShelfHeight: CGFloat {
        get { self[WorkspaceStyleShelfKey.self] }
        set { self[WorkspaceStyleShelfKey.self] = newValue }
    }
}

struct LuttyWorkspaceSplit<Main: View, Inspector: View>: View {
    @Environment(\.guidedTutorials) private var tutorials
    @Environment(\.paletteJump) private var paletteJump
    @Environment(\.workspaceTrayInset) private var trayInset
    @Environment(\.workspaceShowsInspector) private var inspectorShown
    let width: CGFloat
    let page: Page
    var inspectorTitle: String?
    var showsInspector = true
    @ViewBuilder let content: () -> Main
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.workspaceTrayInset, 0)
                // The shared tray is drawn over this space by WorkspaceView, so it is the same view on every tab.
                Color.clear.frame(height: trayInset).accessibilityHidden(true)
            }
            if showsInspector && inspectorShown {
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
                inspectorScroll
                    .modifier(InspectorAutoScroll(tutorials: tutorials, jump: paletteJump, proxy: proxy))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(width: width)
        .background(LuttyTheme.inspector)
        .environment(\.workspaceTrayInset, 0)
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

/// Scrolls the inspector to the current tutorial step and to the command palette's control, whichever exist.
private struct InspectorAutoScroll: ViewModifier {
    let tutorials: GuidedTutorials?
    let jump: PaletteJumpModel?
    let proxy: ScrollViewProxy

    @ViewBuilder
    func body(content: Content) -> some View {
        switch (tutorials, jump) {
        case let (tutorials?, jump?):
            content
                .modifier(TutorialAutoScroll(tutorials: tutorials, area: .inspector, proxy: proxy))
                .modifier(PaletteAutoScroll(jump: jump, proxy: proxy))
        case let (tutorials?, nil):
            content.modifier(TutorialAutoScroll(tutorials: tutorials, area: .inspector, proxy: proxy))
        case let (nil, jump?):
            content.modifier(PaletteAutoScroll(jump: jump, proxy: proxy))
        case (nil, nil):
            content
        }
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
