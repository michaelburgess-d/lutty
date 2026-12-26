import AppKit
import LuttyCore
import SwiftUI

/// Resolved column layout handed from `WorkspaceView` to the active surface and its split.
/// `WorkspaceView` draws the one persistent tray at the bottom of the preview column; the first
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

/// Preferred arrow edge for popovers anchored inside the Inspector (`UX-134`): opens toward the preview column
/// (`.leading` when Inspector is on the right, `.trailing` when Inspector is on the left).
private struct InspectorPopoverEdgeKey: EnvironmentKey {
    static let defaultValue: Edge = .leading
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

    var inspectorPopoverEdge: Edge {
        get { self[InspectorPopoverEdgeKey.self] }
        set { self[InspectorPopoverEdgeKey.self] = newValue }
    }
}

/// The single inspector region host: 1 pt draggable divider against the preview (`UX-288`), masthead,
/// section-tracker Collapse All rule, and auto-scrolling disclosure stack. Mounted by `LuttyWorkspaceSplit`
/// when the inspector is visible.
@MainActor
struct WorkspaceInspectorHost<Inspector: View>: View {
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.guidedTutorials) private var tutorials
    @Environment(\.paletteJump) private var paletteJump
    @Environment(\.workspaceChromeBleed) private var chromeBleed
    /// The inspector's mounted sections, for the masthead Collapse All control (plan 57, `UX-022`).
    @StateObject private var sectionTracker = LuttySectionTracker()

    let width: CGFloat
    var side: LayoutSide = .left
    var windowWidth: CGFloat? = nil
    let title: String
    let page: Page
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        InspectorColumnLayout(side: side, inspectorWidth: width) {
            VStack(spacing: 0) {
                if workspace.frameFinderOpen {
                    FrameFinderInspector(
                        workspace: workspace,
                        controller: workspace.frameFinder,
                        inspectorWidth: width
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .modifier(ShortcutGuideCover(model: workspace.shortcutGuide))
                } else {
                HStack(alignment: .center, spacing: 8) {
                    LuttyPaneMasthead(title: title, page: page, inspectorWidth: width)
                    LuttySectionsChevron(tracker: sectionTracker, page: page)
                }
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.top, LuttyPaneMasthead.verticalPadding)
                .padding(.bottom, 4)
                VStack(spacing: 0) {
                if page == .looks && workspace.showsStylesTargetHeader {
                    StylesEditingTargetHeader(workspace: workspace)
                        .padding(.horizontal, LuttyTheme.paneInset)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                }
                if page == .settings {
                    VStack(spacing: 0) {
                        LuttySettingsPinnedHeader(workspace: workspace)
                            .padding(.horizontal, LuttyTheme.paneInset)
                            .padding(.top, 8)
                            .padding(.bottom, 6)
                        inspectorScrollContainer
                    }
                    .tutorialViewport(.inspector)
                } else if hasPinnedPrimaryActionHeader {
                    VStack(spacing: 0) {
                        pinnedPrimaryActionHeader
                            .padding(.horizontal, LuttyTheme.paneInset)
                            .padding(.top, 8)
                            .padding(.bottom, 8)
                            .environment(\.luttySectionTint, LuttyTheme.railAccent(for: page))
                        inspectorScrollContainer
                    }
                    .tutorialViewport(.inspector)
                } else {
                    inspectorScrollContainer
                        .tutorialViewport(.inspector)
                }
                }
                .modifier(ShortcutGuideCover(model: workspace.shortcutGuide))
                }
            }
            .frame(width: width)
            // Only the background runs under the top safe area in native full screen; the masthead stays below it.
            .background { LuttyTheme.inspector.ignoresSafeArea(.container, edges: chromeBleed) }

            InspectorResizeDivider(
                workspace: workspace,
                currentWidth: width,
                side: side,
                windowWidth: windowWidth,
                chromeBleed: chromeBleed
            )
            .zIndex(2)
        }
        .environment(\.inspectorPopoverEdge, side == .left ? .trailing : .leading)
    }

    /// True when the active tab pins its UXP-2 `PrimaryActionHeader` directly above the scroll container (`HCI-B7`).
    /// Never accesses `workspace.unify` or `workspace.record` eagerly.
    private var hasPinnedPrimaryActionHeader: Bool {
        guard workspace.hasActiveProject else { return false }
        switch page {
        case .media:
            return workspace.collectionsActive || workspace.clipsActive
        case .export, .batch, .automation, .unify:
            return true
        case .record:
            return workspace.loadedRecord?.section == .composite
        default:
            return false
        }
    }

    @ViewBuilder
    private var pinnedPrimaryActionHeader: some View {
        switch page {
        case .media:
            if workspace.collectionsActive {
                CollectionsPrimaryActionHeader(collections: workspace.collections)
            } else if workspace.clipsActive {
                ClipSequencePrimaryActionHeader(clips: workspace.clips)
            }
        case .export:
            if workspace.activeProject?.kind == .reel {
                ReelExportPinnedHeader(workspace: workspace, unify: workspace.unify)
            } else if workspace.activeProject?.kind == .composite {
                CompositeExportPinnedHeader(workspace: workspace, composite: workspace.record.composite)
            } else {
                ExportPrimaryActionHeader(workspace: workspace, tutorials: workspace.tutorials)
            }
        case .batch:
            BatchPrimaryActionHeader(workspace: workspace, tutorials: workspace.tutorials)
        case .automation:
            WorkflowsPrimaryActionHeader(workspace: workspace, automation: workspace.automation)
        case .unify:
            if workspace.composeSection == .composite {
                CompositePrimaryActionHeader(workspace: workspace, record: workspace.record, composite: workspace.record.composite)
            } else {
                UnifyPrimaryActionHeader(workspace: workspace, unify: workspace.unify)
            }
        case .record:
            if workspace.loadedRecord?.section == .composite {
                CompositePrimaryActionHeader(workspace: workspace, record: workspace.record, composite: workspace.record.composite)
            }
        default:
            EmptyView()
        }
    }

    private var inspectorScrollContainer: some View {
        ScrollViewReader { proxy in
            inspectorScroll
                .modifier(InspectorAutoScroll(tutorials: tutorials, jump: paletteJump, proxy: proxy))
                .onChange(of: workspace.styleLibraryScrollRequest) { _, _ in
                    guard page == .looks else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(30))
                        luttyWithAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo("lutty.styles.library.header", anchor: .top)
                        }
                    }
                }
                .task(id: workspace.layoutStore.privacyCheckScrollRequest) {
                    guard workspace.layoutStore.privacyCheckScrollRequest != nil else { return }
                    // The tab and the section may still be opening, so it tries again until they are there.
                    for delay in [30, 120, 250, 400] {
                        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                        proxy.scrollTo(CompositePrivacyCheckSection.scrollID, anchor: .top)
                    }
                    workspace.layoutStore.privacyCheckScrollRequest = nil
                }
        }
        .frame(maxHeight: .infinity)
    }

    private var inspectorScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
                inspector()
                // At the end of the content, so it never takes height from it or cuts it off.
                LuttyWatermarkWordmark(accent: LuttyTheme.railAccent(for: page))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(LuttyTheme.paneInset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.luttySectionTracker, sectionTracker)
        .environment(\.luttySectionTint, LuttyTheme.railAccent(for: page))
    }
}

/// Draggable 1 pt divider between Preview and Inspector (`UX-288`, `IDEAS #6`) with an invisible 12 pt hit strip
/// mostly on the preview's side of the line, clear of the Inspector's scroll bar, `300...520 pt` range, light detents at `368` and `396 pt`, mirrored drag direction in
/// left-bias mode (`UX-134`), double-click reset to automatic width, and horizontal resize cursor on hover.
@MainActor
private struct InspectorResizeDivider: View {
    let workspace: Workspace
    let currentWidth: CGFloat
    let side: LayoutSide
    let windowWidth: CGFloat?
    let chromeBleed: Edge.Set

    @StateObject private var interaction = Interaction()
    @GestureState private var dragGestureActive = false

    @MainActor
    private final class Interaction: ObservableObject {
        @Published var isHovered = false
        @Published var isDragging = false
        var dragStartWidth: CGFloat?
        private var cursorPushed = false

        func setHovered(_ inside: Bool) {
            isHovered = inside
            updateCursor()
        }

        func setDragging(_ active: Bool) {
            isDragging = active
            updateCursor()
        }

        func endDrag() {
            dragStartWidth = nil
            setDragging(false)
        }

        func tearDown() {
            isHovered = false
            isDragging = false
            dragStartWidth = nil
            updateCursor()
        }

        private func updateCursor() {
            let wantsCursor = isHovered || isDragging
            if wantsCursor && !cursorPushed {
                NSCursor.resizeLeftRight.push()
                cursorPushed = true
            } else if !wantsCursor && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
    }

    private var lineColor: Color {
        (interaction.isHovered || interaction.isDragging)
            ? LuttyTheme.accent.opacity(0.65)
            : LuttyTheme.divider
    }

    var body: some View {
        Rectangle()
            .fill(lineColor)
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: chromeBleed)
            .overlay {
                Color.clear
                    .frame(width: 12)
                    .contentShape(Rectangle())
                    // `side` is the Inspector's side of the window, so the preview is the other way.
                    .offset(x: side == .left ? 4 : -4)
                    .onHover { interaction.setHovered($0) }
                    .onTapGesture(count: 2) {
                        workspace.setInspectorWidth(nil)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .global)
                            .updating($dragGestureActive) { _, state, _ in
                                state = true
                            }
                            .onChanged { value in
                                guard value.translation.width.isFinite else { return }
                                var activeRoomLimit: Double? = nil
                                if let windowWidth, windowWidth.isFinite {
                                    let roomLimit = Double(windowWidth) - LayoutPreferences.minimumWindowNonInspectorWidth
                                    guard roomLimit >= LayoutPreferences.inspectorWidthRange.lowerBound else {
                                        interaction.endDrag()
                                        return
                                    }
                                    activeRoomLimit = roomLimit
                                }
                                if interaction.dragStartWidth == nil {
                                    interaction.dragStartWidth = currentWidth
                                    interaction.setDragging(true)
                                }
                                let start = interaction.dragStartWidth ?? currentWidth
                                let delta = side == .left ? value.translation.width : -value.translation.width
                                var raw = Double(start + delta)
                                if let roomLimit = activeRoomLimit {
                                    raw = min(raw, roomLimit)
                                }
                                if var snapped = LayoutPreferences.snappedInspectorWidth(raw) {
                                    if let roomLimit = activeRoomLimit {
                                        snapped = min(snapped, roomLimit)
                                    }
                                    workspace.setInspectorWidth(snapped)
                                }
                            }
                            .onEnded { _ in
                                interaction.endDrag()
                            }
                    )
                    .optionTooltip(
                        "Resize Inspector",
                        detail: "Drag to resize the Inspector · double-click for automatic width"
                    )
                    .accessibilityLabel("Resize Inspector")
                    .accessibilityValue("\(Int(currentWidth.rounded())) points")
                    .accessibilityHint("Drag to resize the Inspector · double-click for automatic width")
                    .accessibilityAdjustableAction { direction in
                        let step: Double = 20
                        let delta: Double = switch direction {
                        case .increment: step
                        case .decrement: -step
                        @unknown default: 0
                        }
                        guard delta != 0 else { return }
                        var activeRoomLimit: Double? = nil
                        if let windowWidth, windowWidth.isFinite {
                            let roomLimit = Double(windowWidth) - LayoutPreferences.minimumWindowNonInspectorWidth
                            guard roomLimit >= LayoutPreferences.inspectorWidthRange.lowerBound else { return }
                            activeRoomLimit = roomLimit
                        }
                        var target = Double(currentWidth) + delta
                        if let roomLimit = activeRoomLimit {
                            target = min(target, roomLimit)
                        }
                        if let clamped = LayoutPreferences.clampedInspectorWidth(target) {
                            let finalWidth = activeRoomLimit.map { min(clamped, $0) } ?? clamped
                            workspace.setInspectorWidth(finalWidth)
                        }
                    }
                    .accessibilityAction(named: "Reset to Automatic Width") {
                        workspace.setInspectorWidth(nil)
                    }
                    .accessibilityIdentifier("lutty.inspector.resizeDivider")
            }
            .onChange(of: dragGestureActive) { _, active in
                if !active { interaction.endDrag() }
            }
            .onChange(of: side) { _, _ in
                interaction.endDrag()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                interaction.tearDown()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                interaction.tearDown()
            }
            .onDisappear { interaction.tearDown() }
    }
}

/// Arranges the Inspector body and its 1 pt preview-edge divider without swapping SwiftUI view identity on side flips.
private struct InspectorColumnLayout: Layout {
    let side: LayoutSide
    let inspectorWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let safeInspector = inspectorWidth.isFinite ? max(0, inspectorWidth) : 0
        let safeHeight: CGFloat = if let height = proposal.height, height.isFinite {
            max(0, height)
        } else {
            0
        }
        return CGSize(width: safeInspector + 1, height: safeHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width >= 0, bounds.height >= 0 else { return }
        let safeInspector = inspectorWidth.isFinite ? max(0, inspectorWidth) : 0
        let dividerWidth: CGFloat = min(1, bounds.width)
        let clampedInspector = min(safeInspector, max(0, bounds.width - dividerWidth))
        let bodySize = ProposedViewSize(width: clampedInspector, height: bounds.height)
        let dividerSize = ProposedViewSize(width: dividerWidth, height: bounds.height)
        if side == .left {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: bodySize)
            subviews[1].place(at: CGPoint(x: bounds.minX + clampedInspector, y: bounds.minY),
                              anchor: .topLeading, proposal: dividerSize)
        } else {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: dividerSize)
            subviews[0].place(at: CGPoint(x: bounds.minX + dividerWidth, y: bounds.minY),
                              anchor: .topLeading, proposal: bodySize)
        }
    }
}

/// Arranges the preview column and optional Inspector while preserving SwiftUI view identity when `side` swaps
/// between `.right` and `.left` (`UX-134`, `OA-4`).
private struct WorkspaceSplitLayout: Layout {
    let side: LayoutSide

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width: CGFloat = if let proposed = proposal.width, proposed.isFinite {
            max(0, proposed)
        } else {
            0
        }
        let height: CGFloat = if let proposed = proposal.height, proposed.isFinite {
            max(0, proposed)
        } else {
            0
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width >= 0, bounds.height >= 0 else { return }
        if subviews.count == 1 {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            return
        }
        let inspectorSize = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: bounds.height))
        let safeInspectorWidth = inspectorSize.width.isFinite ? max(0, inspectorSize.width) : 0
        let inspectorTotal = min(bounds.width, safeInspectorWidth)
        let previewWidth = max(0, bounds.width - inspectorTotal)
        let previewProposal = ProposedViewSize(width: previewWidth, height: bounds.height)
        let inspectorProposal = ProposedViewSize(width: inspectorTotal, height: bounds.height)
        if side == .left {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                              anchor: .topLeading, proposal: inspectorProposal)
            subviews[0].place(at: CGPoint(x: bounds.minX + inspectorTotal, y: bounds.minY),
                              anchor: .topLeading, proposal: previewProposal)
        } else {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                              anchor: .topLeading, proposal: previewProposal)
            subviews[1].place(at: CGPoint(x: bounds.minX + previewWidth, y: bounds.minY),
                              anchor: .topLeading, proposal: inspectorProposal)
        }
    }
}

struct LuttyWorkspaceSplit<Main: View, Inspector: View>: View {
    @Environment(\.workspaceLayoutContext) private var layoutContext
    let width: CGFloat
    let page: Page
    var windowWidth: CGFloat? = nil
    var inspectorTitle: String?
    var showsInspector: Bool? = nil
    @ViewBuilder let content: () -> Main
    @ViewBuilder let inspector: () -> Inspector

    var body: some View {
        let inspectorVisible = (showsInspector ?? true) && (layoutContext?.layout.showsInspector ?? true)
        let side = layoutContext?.layout.side ?? .left
        let nestedContext = layoutContext.map { $0.reservingTray() }
        WorkspaceSplitLayout(side: side) {
            VStack(spacing: 0) {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.workspaceLayoutContext, nestedContext)
                // The shared tray is drawn over this space by WorkspaceView, so it is the same view on every tab.
                // Unconditional so toggling tray height between 0 and > 0 never changes content()'s identity.
                Color.clear.frame(height: layoutContext?.pendingTrayInset ?? 0).accessibilityHidden(true)
            }
            if inspectorVisible {
                WorkspaceInspectorHost(width: width, side: side, windowWidth: windowWidth,
                                       title: inspectorTitle ?? page.rawValue, page: page,
                                       inspector: inspector)
                    .environment(\.workspaceLayoutContext, nestedContext)
                    .zIndex(1)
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
