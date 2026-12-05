import LuttyCore
import SwiftUI

/// Resolved column layout handed from `WorkspaceView` to the active surface and its split.
/// `WorkspaceView` draws the one persistent tray at the bottom of the left-hand column; the first
/// `LuttyWorkspaceSplit` below it reserves `pendingTrayInset` once under its content and passes `reservingTray()`
/// down so a nested split never reserves the tray twice.
struct WorkspaceLayoutContext: Equatable {
    let layout: LuttyCore.PreviewLayout
    var trayReserved = false

    var pendingTrayInset: CGFloat { trayReserved ? 0 : layout.trayHeight }

    func reservingTray() -> WorkspaceLayoutContext {
        var copy = self
        copy.trayReserved = true
        return copy
    }
}

private struct WorkspaceLayoutContextKey: EnvironmentKey {
    static let defaultValue: WorkspaceLayoutContext? = nil
}

/// The safe-area edges the window chrome's backgrounds and 1 pt dividers extend under (plan 57): the top in native
/// full screen, so the inspector and rail run to the top of the screen like the preview, with no band above them.
/// Only the backgrounds and dividers extend; the masthead and rail buttons keep their places. `WorkspaceView` sets it.
private struct WorkspaceChromeBleedKey: EnvironmentKey {
    static let defaultValue: Edge.Set = []
}

extension EnvironmentValues {
    var workspaceLayoutContext: WorkspaceLayoutContext? {
        get { self[WorkspaceLayoutContextKey.self] }
        set { self[WorkspaceLayoutContextKey.self] = newValue }
    }

    var workspaceChromeBleed: Edge.Set {
        get { self[WorkspaceChromeBleedKey.self] }
        set { self[WorkspaceChromeBleedKey.self] = newValue }
    }
}

/// The single inspector region host: 1 pt leading divider, masthead, section-tracker chevron rule, and
/// auto-scrolling disclosure stack. Mounted by `LuttyWorkspaceSplit` when the inspector is visible.
@MainActor
struct WorkspaceInspectorHost<Inspector: View>: View {
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.guidedTutorials) private var tutorials
    @Environment(\.paletteJump) private var paletteJump
    @Environment(\.workspaceChromeBleed) private var chromeBleed
    /// The inspector's mounted sections, for the masthead chevron (plan 57).
    @StateObject private var sectionTracker = LuttySectionTracker()

    let width: CGFloat
    let title: String
    let page: Page
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                .ignoresSafeArea(.container, edges: chromeBleed)
            VStack(spacing: 0) {
                LuttyPaneMasthead(title: title, page: page)
                    .padding(.horizontal, LuttyTheme.paneInset)
                    .padding(.vertical, LuttyPaneMasthead.verticalPadding)
                mastheadRule
                if page == .looks {
                    StylesEditingTargetHeader(workspace: workspace)
                        .padding(.horizontal, LuttyTheme.paneInset)
                        .padding(.top, 10)
                        .padding(.bottom, 8)
                    Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                        .padding(.horizontal, LuttyTheme.paneInset)
                }
                ScrollViewReader { proxy in
                    inspectorScroll
                        .modifier(InspectorAutoScroll(tutorials: tutorials, jump: paletteJump, proxy: proxy))
                        .onChange(of: workspace.styleLibraryScrollRequest) { _, _ in
                            guard page == .looks else { return }
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(30))
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    proxy.scrollTo("lutty.styles.library.header", anchor: .top)
                                }
                            }
                        }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(width: width)
            // Only the background runs under the top safe area in native full screen; the masthead stays below it.
            .background { LuttyTheme.inspector.ignoresSafeArea(.container, edges: chromeBleed) }
        }
    }

    /// The rule under the masthead, in the same place on every tab and full page, with the Collapse All / Expand
    /// All chevron at its trailing end (plan 57). The chevron overhangs the 1pt rule, so it draws above the scroll.
    private var mastheadRule: some View {
        Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            .padding(.horizontal, LuttyTheme.paneInset)
            .overlay(alignment: .trailing) {
                LuttySectionsChevron(tracker: sectionTracker, page: page)
                    .padding(.trailing, LuttyTheme.paneInset)
            }
            .zIndex(1)
    }

    private var inspectorScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14, content: inspector)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LuttyTheme.paneInset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .tutorialViewport(.inspector)
        .environment(\.luttySectionTracker, sectionTracker)
    }
}

struct LuttyWorkspaceSplit<Main: View, Inspector: View>: View {
    @Environment(\.workspaceLayoutContext) private var layoutContext
    let width: CGFloat
    let page: Page
    var inspectorTitle: String?
    var showsInspector: Bool? = nil
    @ViewBuilder let content: () -> Main
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        let inspectorVisible = (showsInspector ?? true) && (layoutContext?.layout.showsInspector ?? true)
        let nestedContext = layoutContext.map { $0.reservingTray() }
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.workspaceLayoutContext, nestedContext)
                // The shared tray is drawn over this space by WorkspaceView, so it is the same view on every tab.
                // Unconditional so toggling tray height between 0 and > 0 never changes content()'s identity.
                Color.clear.frame(height: layoutContext?.pendingTrayInset ?? 0).accessibilityHidden(true)
            }
            if inspectorVisible {
                WorkspaceInspectorHost(width: width, title: inspectorTitle ?? page.rawValue, page: page,
                                       inspector: inspector)
                    .environment(\.workspaceLayoutContext, nestedContext)
            }
        }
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
