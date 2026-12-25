import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

// MARK: - NLEVideoLaneView

@MainActor
private final class NLEReorderDragState: ObservableObject {
    @Published var draggingItemID: String?
    @Published var draggingFromIndex: Int?
    @Published var targetItemIndex: Int?
    @Published var insertionX: CGFloat?
    /// Where the gesture under way started, kept after Escape has put its shot back.
    var start: CGPoint?
    var token: Int?

    func reset() {
        draggingItemID = nil
        draggingFromIndex = nil
        targetItemIndex = nil
        insertionX = nil
    }
}

private struct NLEReorderStep: Identifiable {
    /// The command's name.
    let id: String
    let target: Int
}

/// Proportional video/segment lane with tiled async filmstrip thumbnails, speed ramp sparklines,
/// per-shot override pip, optional coverage/suggested-cut slots, hover trim handles,
/// transition join bowties, and bottom `NLEEffectBadgeStrip`.
package struct NLEVideoLaneView<CoverageOverlay: View, SuggestedCutsOverlay: View>: View {
    package let items: [NLEVideoItem]
    package let joins: [NLETransitionItem]
    package let duration: Double
    package let pixelsPerSecond: Double
    package let contentWidth: CGFloat
    package var viewportWidth: CGFloat = 0
    package let height: CGFloat
    package let capabilities: NLETimelineCapabilities
    package var compact: Bool = false
    package var singleClipDifferenceBadges: Bool = false
    package var fileWideEffects: [NLEEffectBadge] = []
    package var snapTargets: [NLESnapTarget] = []
    package var snappingEnabled: Bool = true
    /// How far one arrow key press moves a focused trim handle.
    package var nudgeSeconds: Double = 1.0 / 30.0
    package let state: NLETimelineViewState
    @ObservedObject package var filmstripLoader: NLEFilmstripLoader
    package let interaction: NLETimelineActionHandler
    package var itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil
    package var onBodySingleClick: ((Double) -> Void)? = nil
    package var onBodyDoubleClick: ((Double) -> Void)? = nil
    package var onBodyDoubleClickItem: ((NLEVideoItem) -> Void)? = nil
    package var onBodySecondaryClick: ((Double) -> Void)? = nil
    package var itemNativeMenu: (@MainActor (NLEVideoItem) -> NSMenu?)? = nil
    package var emptyLaneNativeMenu: (@MainActor () -> NSMenu?)? = nil
    @ViewBuilder package var coverageOverlay: () -> CoverageOverlay
    @ViewBuilder package var suggestedCutsOverlay: () -> SuggestedCutsOverlay

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var reorderState = NLEReorderDragState()
    @GestureState private var isReorderPressed = false

    package init(
        items: [NLEVideoItem],
        joins: [NLETransitionItem],
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat = 0,
        height: CGFloat,
        capabilities: NLETimelineCapabilities,
        compact: Bool = false,
        singleClipDifferenceBadges: Bool = false,
        fileWideEffects: [NLEEffectBadge] = [],
        snapTargets: [NLESnapTarget] = [],
        snappingEnabled: Bool = true,
        nudgeSeconds: Double = 1.0 / 30.0,
        state: NLETimelineViewState,
        filmstripLoader: NLEFilmstripLoader,
        interaction: NLETimelineActionHandler,
        itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil,
        onBodySingleClick: ((Double) -> Void)? = nil,
        onBodyDoubleClick: ((Double) -> Void)? = nil,
        onBodyDoubleClickItem: ((NLEVideoItem) -> Void)? = nil,
        onBodySecondaryClick: ((Double) -> Void)? = nil,
        itemNativeMenu: (@MainActor (NLEVideoItem) -> NSMenu?)? = nil,
        emptyLaneNativeMenu: (@MainActor () -> NSMenu?)? = nil,
        @ViewBuilder coverageOverlay: @escaping () -> CoverageOverlay,
        @ViewBuilder suggestedCutsOverlay: @escaping () -> SuggestedCutsOverlay
    ) {
        self.items = items
        self.joins = joins
        self.duration = duration
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.viewportWidth = viewportWidth
        self.height = height
        self.capabilities = capabilities
        self.compact = compact
        self.singleClipDifferenceBadges = singleClipDifferenceBadges
        self.fileWideEffects = fileWideEffects
        self.snapTargets = snapTargets
        self.snappingEnabled = snappingEnabled
        self.nudgeSeconds = nudgeSeconds
        self.state = state
        self.filmstripLoader = filmstripLoader
        self.interaction = interaction
        self.itemAccessibilityLabel = itemAccessibilityLabel
        self.onBodySingleClick = onBodySingleClick
        self.onBodyDoubleClick = onBodyDoubleClick
        self.onBodyDoubleClickItem = onBodyDoubleClickItem
        self.onBodySecondaryClick = onBodySecondaryClick
        self.itemNativeMenu = itemNativeMenu
        self.emptyLaneNativeMenu = emptyLaneNativeMenu
        self.coverageOverlay = coverageOverlay
        self.suggestedCutsOverlay = suggestedCutsOverlay
    }

    private var badgeStripHeight: CGFloat {
        compact ? NLETimelineLayout.compactBadgeStripHeight : NLETimelineLayout.standardBadgeStripHeight
    }
    private var tileWidth: CGFloat { max(24, min(64, height * 1.45)) }

    private func displayedBadges(for item: NLEVideoItem) -> [NLEEffectBadge] {
        singleClipDifferenceBadges ? item.shotOnlyEffects : item.effects
    }

    package var body: some View {
        let scale = Double(max(1, displayScale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let effectiveViewport = viewportWidth > 0 ? viewportWidth : state.lastViewportWidth
        let window = state.visibleXWindow(
            contentWidth: contentWidth,
            viewportWidth: effectiveViewport,
            overscanPoints: 256
        )
        let visibleRange = state.visibleTimeRange(
            duration: duration,
            viewportWidth: effectiveViewport,
            overscanPoints: 256
        )
        let requests = computeTileRequests(visibleRange: visibleRange)
        let requestSig = tileSignature(for: requests)
        let hasAnyBadges = items.contains { !displayedBadges(for: $0).isEmpty }
        let joinHitHeight = hasAnyBadges ? max(8, height - badgeStripHeight) : height

        ZStack(alignment: .topLeading) {
            // 1. Base lane background (with empty-lane context menu when provided, UX-081)
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.6))
                .frame(width: contentWidth, height: height)
                .nleContextMenu(native: emptyLaneNativeMenu)

            // 2. Proportional video items (visuals + inset upper-body gesture surface, badges strictly above)
            ForEach(Array(items.enumerated()), id: \.element.id) { itemIndex, item in
                videoItemSlot(
                    item: item,
                    itemIndex: itemIndex,
                    windowStartX: window.startX,
                    windowEndX: window.startX + window.width,
                    scale: scale,
                    emphasise: emphasise
                )
            }

            // 2b. File-wide effect badges rendered ONCE at the leading lane head (`UX-084`)
            if singleClipDifferenceBadges, !fileWideEffects.isEmpty, contentWidth >= 48 {
                fileWideEffectStripOverlay(effectiveViewport: effectiveViewport)
            }

            // 3. Optional coverage / keyframe overlay slot (individual overlays control hit-testing so Lost spans can be clicked)
            coverageOverlay()

            // 4. Optional suggested cuts slot
            suggestedCutsOverlay()

            // 5. Transition / cut joins layered strictly ABOVE segment body gestures (`UX-080`, `UX-090`)
            transitionJoinsOverlay(joinHitHeight: joinHitHeight)

            // 5b. Live vertical drop-insertion indicator while dragging a reorderable clip
            if let dropX = reorderState.insertionX {
                reorderInsertionIndicator(atX: dropX)
            }

            // 6. The trim in progress: what goes, where the edge is, and the new length (`UX-080`)
            NLETrimDragOverlay(
                drag: state.drag, state: state, pixelsPerSecond: pixelsPerSecond, contentWidth: contentWidth,
                viewportWidth: viewportWidth, height: height, isShotLane: true
            )
        }
        .coordinateSpace(name: "nleVideoLane")
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .onContinuousHover { phase in
            state.pointerTime = if case .active(let location) = phase, pixelsPerSecond > 0 {
                NLETimelineGeometry.time(forX: Double(location.x), pixelsPerSecond: pixelsPerSecond, duration: duration)
            } else {
                nil
            }
        }
        .onAppear {
            filmstripLoader.updateVisibleTiles(requests, sourceSignature: sourceSignature)
        }
        .onChange(of: requestSig) { _, _ in
            filmstripLoader.updateVisibleTiles(requests, sourceSignature: sourceSignature)
        }
        .onChange(of: isReorderPressed) { _, pressed in
            // Reached without `onEnded` when the gesture was taken away.
            if !pressed, reorderState.start != nil { endReorder(cancelling: true) }
        }
        .onDisappear {
            if reorderState.start != nil { endReorder(cancelling: true) }
        }
    }

    @ViewBuilder
    private func videoItemSlot(
        item: NLEVideoItem,
        itemIndex: Int,
        windowStartX: CGFloat,
        windowEndX: CGFloat,
        scale: Double,
        emphasise: Bool
    ) -> some View {
        let rect = NLETimelineGeometry.rect(
            for: item.timeRange,
            pixelsPerSecond: pixelsPerSecond,
            height: Double(height),
            displayScale: scale
        )
        let itemWidth = max(2, rect.width)
        let itemBadges = displayedBadges(for: item)
        let showBadges = !itemBadges.isEmpty && itemWidth >= 22
        let effectiveBadgeHeight: CGFloat = showBadges ? badgeStripHeight : 0
        let upperBodyHeight = max(8, height - effectiveBadgeHeight)
        let a11yLabel = itemAccessibilityLabel?(item) ?? defaultAccessibilityLabel(for: item)
        let leadingCover = joinInset(forEdgeOf: item, isLeading: true)
        let trailingCover = joinInset(forEdgeOf: item, isLeading: false)
        // Handles sit just inside what a cut or transition covers, so both ends can be reached at every cut.
        let handleWidth: CGFloat? = capabilities.canTrim && item.canTrim && item.kind != .gap
            ? NLETimelineGeometry.trimHandleWidth(
                itemWidth: Double(itemWidth), leadingCover: Double(leadingCover), trailingCover: Double(trailingCover)
            ).map { CGFloat($0) }
            : nil
        let canReorder = capabilities.canReorder && !item.isLocked && items.count > 1
        let isDraggingThis = reorderState.draggingItemID == item.id
        let leadingInset = leadingCover + (handleWidth ?? 0)
        let trailingInset = trailingCover + (handleWidth ?? 0)
        let gestureWidth = max(0, itemWidth - leadingInset - trailingInset)
        let isHoverHighlighted = state.highlightedItemID == item.id

        ZStack(alignment: .topLeading) {
            // Decorative visual body (never swallows clicks)
            videoItemBody(
                item: item,
                itemMinX: rect.minX,
                width: itemWidth,
                windowStartX: windowStartX,
                windowEndX: windowEndX,
                emphasise: emphasise,
                isHoverHighlighted: isHoverHighlighted,
                displayedBadgesCount: itemBadges.count,
                // The selected shot's grips always show, so its words start after them.
                gripInsets: item.isSelected && handleWidth != nil ? (leadingCover + 8, trailingCover + 8) : (0, 0)
            )
            .opacity(isDraggingThis ? 0.60 : 1.0)
            .allowsHitTesting(false)

            // Upper-body interactive gesture region inset away from trim handles and joins
            if gestureWidth > 0 {
                itemBodyGestureSurface(
                    item: item,
                    itemIndex: itemIndex,
                    itemStartX: rect.minX + leadingInset,
                    width: gestureWidth,
                    bodyHeight: upperBodyHeight,
                    scale: scale,
                    canReorder: canReorder,
                    accessibilityLabel: a11yLabel
                )
                .offset(x: leadingInset)
            }

            // Trim handles (`UX-080`), always visible on the selected shot
            if let handleWidth {
                trimHandle(item: item, edge: .leading, width: handleWidth, height: upperBodyHeight)
                    .offset(x: leadingCover)
                trimHandle(item: item, edge: .trailing, width: handleWidth, height: upperBodyHeight)
                    .offset(x: itemWidth - trailingCover - handleWidth)
            }

            // Bottom per-shot effect badge strip — layered strictly ABOVE body gestures!
            if showBadges {
                videoItemBadgeStrip(
                    item: item,
                    badges: itemBadges,
                    itemWidth: itemWidth,
                    effectiveBadgeHeight: effectiveBadgeHeight
                )
            }
        }
        .frame(width: itemWidth, height: height, alignment: .topLeading)
        .offset(x: rect.minX)
    }

    private func trimHandle(item: NLEVideoItem, edge: NLETrimEdge, width: CGFloat, height: CGFloat) -> some View {
        NLETrimHandleView(
            itemID: item.id,
            itemTitle: item.title,
            itemRange: item.timeRange,
            isFreeze: item.kind == .freeze,
            isSelected: item.isSelected,
            edge: edge,
            width: width,
            height: height,
            pixelsPerSecond: pixelsPerSecond,
            nudge: nudgeSeconds,
            snapTargets: snapTargets,
            snappingEnabled: snappingEnabled,
            state: state,
            onCommitDelta: { delta in
                interaction.trimEdge(id: item.id, edge: edge, delta: delta)
            }
        )
    }

    private func videoItemBadgeStrip(
        item: NLEVideoItem,
        badges: [NLEEffectBadge],
        itemWidth: CGFloat,
        effectiveBadgeHeight: CGFloat
    ) -> some View {
        NLEEffectBadgeStrip(
            badges: badges,
            availableWidth: max(0, itemWidth - 4),
            compact: compact,
            canToggleBypass: capabilities.canToggleEffectBypass,
            preserveTimeBadges: singleClipDifferenceBadges,
            preferCategorySummary: !item.isSelected
        ) { badge, optionHeld in
            interaction.selectEffectBadge(
                itemID: item.id,
                badge: badge,
                toggleBypass: optionHeld && badge.canToggleBypass && capabilities.canToggleEffectBypass
            )
        }
        .frame(width: max(0, itemWidth - 2), height: effectiveBadgeHeight, alignment: .leading)
        .padding(.horizontal, 1)
        .offset(y: height - effectiveBadgeHeight)
    }

    private func fileWideEffectStripOverlay(effectiveViewport: CGFloat) -> some View {
        NLEFileWideEffectHeadStrip(
            badges: fileWideEffects,
            availableWidth: min(max(60, effectiveViewport * 0.65), max(48, contentWidth - 8)),
            compact: compact,
            canToggleBypass: capabilities.canToggleEffectBypass
        ) { badge, optionHeld in
            let targetItemID = items.first(where: { $0.isSelected })?.id ?? items.first?.id ?? "file"
            interaction.selectEffectBadge(
                itemID: targetItemID,
                badge: badge,
                toggleBypass: optionHeld && badge.canToggleBypass && capabilities.canToggleEffectBypass
            )
        }
        .offset(x: 4, y: max(2, height - badgeStripHeight - 2))
    }

    @ViewBuilder
    private func transitionJoinsOverlay(joinHitHeight: CGFloat) -> some View {
        // The cuts on either side of the selected shot show a + for adding a transition there.
        let selectedShotID = singleClipDifferenceBadges ? items.first(where: { $0.isSelected && $0.kind == .clip })?.id : nil
        ForEach(joins) { join in
            let touchesSelectedShot = selectedShotID != nil
                && (join.beforeItemID == selectedShotID || join.afterItemID == selectedShotID)
            let canRemoveCut = join.kind == .cut && join.duration <= 0 && capabilities.canSplit && capabilities.canTrim
            NLETransitionJoinView(
                join: join,
                pixelsPerSecond: pixelsPerSecond,
                laneHeight: height,
                hitHeight: joinHitHeight,
                compact: compact,
                canEdit: join.isEditable && capabilities.canEditTransitions,
                canRemoveCut: canRemoveCut,
                isSelected: join.isSelected || state.selectedTransitionID == join.id,
                isHighlighted: state.highlightedTransitionID == join.id,
                showsAddTransition: touchesSelectedShot,
                shotTitles: shotTitles(around: join),
                drag: state.drag,
                onSelect: {
                    state.selectedTransitionID = join.id
                    interaction.selectTransition(id: join.id)
                },
                onResize: { newDuration in
                    interaction.resizeTransition(id: join.id, duration: newDuration)
                },
                onRemoveCut: canRemoveCut ? {
                    interaction.removeCut(joinID: join.id)
                } : nil,
                onRemoveTransition: join.isEditable && interaction.onRemoveTransition != nil ? {
                    interaction.removeTransition(joinID: join.id)
                } : nil
            )
        }
    }

    private func joinInset(forEdgeOf item: NLEVideoItem, isLeading: Bool) -> CGFloat {
        for join in joins {
            let touches = isLeading ? (join.beforeItemID == item.id) : (join.afterItemID == item.id)
            guard touches else { continue }
            let interactive = (join.isEditable && capabilities.canEditTransitions)
                || (join.kind == .cut && join.duration <= 0 && capabilities.canTrim)
                || join.duration > 0
            guard interactive else { continue }
            if join.kind == .cut && join.duration <= 0 {
                return 8
            }
            let chipWidth = max(compact ? 22 : 28, CGFloat(join.duration * pixelsPerSecond))
            return max(6, chipWidth * 0.5)
        }
        return 0
    }

    /// How much of the shot's end a transition marker covers. A plain cut covers nothing.
    private func transitionInset(forEdgeOf item: NLEVideoItem, isLeading: Bool) -> CGFloat {
        guard let join = joins.first(where: { (isLeading ? $0.beforeItemID : $0.afterItemID) == item.id }),
              join.duration > 0 else { return 0 }
        return max(compact ? 22 : 28, CGFloat(join.duration * pixelsPerSecond)) * 0.5
    }

    /// The shots a join sits between, for its spoken name.
    private func shotTitles(around join: NLETransitionItem) -> (before: String, after: String)? {
        guard let before = items.first(where: { $0.id == join.afterItemID })?.title, !before.isEmpty,
              let after = items.first(where: { $0.id == join.beforeItemID })?.title, !after.isEmpty else { return nil }
        return (before, after)
    }

    @ViewBuilder
    private func itemBodyGestureSurface(
        item: NLEVideoItem,
        itemIndex: Int,
        itemStartX: CGFloat,
        width: CGFloat,
        bodyHeight: CGFloat,
        scale: Double,
        canReorder: Bool,
        accessibilityLabel: String
    ) -> some View {
        if canReorder {
            let singleTapAction: (CGPoint) -> Void = { location in
                let laneX = Double(itemStartX + location.x)
                if let onBodySingleClick {
                    onBodySingleClick(laneX)
                } else {
                    interaction.selectItem(id: item.id)
                }
            }
            Color.clear
                .frame(width: width, height: bodyHeight)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    if let onBodyDoubleClickItem {
                        onBodyDoubleClickItem(item)
                    } else if let onBodyDoubleClick {
                        onBodyDoubleClick(Double(itemStartX + width * 0.5))
                    } else {
                        interaction.selectItem(id: item.id)
                    }
                }
                .onTapGesture(count: 1, coordinateSpace: .local) { location in
                    singleTapAction(location)
                }
                .gesture(reorderDragGesture(item: item, itemIndex: itemIndex, scale: scale))
                .nleContextMenu(
                    native: itemNativeMenu.map { build in { @MainActor in build(item) } }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityActions {
                    ForEach(reorderSteps(from: itemIndex)) { step in
                        Button(step.id) { interaction.reorderItem(from: itemIndex, to: step.target) }
                    }
                }
                .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityAction {
                    interaction.selectItem(id: item.id)
                }
                .optionTooltip(accessibilityLabel, detail: "Drag to change the order, and press Escape to cancel. Right-click for more.")
        } else {
            let hasContextMenu = itemNativeMenu != nil
            let singleHandler: (EditorClicks.Click) -> Void = { click in
                // Control-click belongs to the context menu when present; never treat it as a scrub click (`IDEAS #4`).
                if hasContextMenu, click.modifiers.contains(.control) { return }
                let laneX = Double(itemStartX + click.point.x)
                if let onBodySingleClick {
                    onBodySingleClick(laneX)
                } else {
                    interaction.selectItem(id: item.id)
                }
            }
            // UX-081: double-click NEVER deletes a shot; it selects/zooms or opens Freeze Length.
            let doubleHandler: ((EditorClicks.Click) -> Void)? = if let onBodyDoubleClickItem {
                { _ in onBodyDoubleClickItem(item) }
            } else if let onBodyDoubleClick {
                { click in onBodyDoubleClick(Double(itemStartX + click.point.x)) }
            } else {
                nil
            }
            // UX-081: right-click NEVER inserts a cut; when a context menu is present, let it own right-click.
            let secondaryHandler: ((EditorClicks.Click) -> Void)? = if hasContextMenu {
                nil
            } else if let onBodySecondaryClick {
                { click in onBodySecondaryClick(Double(itemStartX + click.point.x)) }
            } else {
                nil
            }

            Color.clear
                .frame(width: width, height: bodyHeight)
                .contentShape(Rectangle())
                .overlay {
                    EditorClicks(
                        single: singleHandler,
                        double: doubleHandler,
                        secondary: secondaryHandler,
                        drag: canScrub ? { point, phase in
                            scrub(toLaneX: Double(itemStartX + point.x), phase: phase)
                        } : nil
                    )
                }
                .nleContextMenu(
                    native: itemNativeMenu.map { build in { @MainActor in build(item) } }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityAction {
                    interaction.selectItem(id: item.id)
                }
                .optionTooltip(accessibilityLabel,
                               detail: hasContextMenu ? "Click to select. Right-click for shot actions." : "Click to select.")
        }
    }

    /// Whether dragging along a shot moves the playhead. Shots that can be reordered drag to a new place instead.
    private var canScrub: Bool {
        capabilities.canScrub && interaction.onScrub != nil && duration > 0 && pixelsPerSecond > 0
    }

    /// Follows the pointer as the ruler does, with the same snapping.
    private func scrub(toLaneX x: Double, phase: EditorClicks.DragPhase) {
        let time = NLETimelineGeometry.time(forX: x, pixelsPerSecond: pixelsPerSecond, duration: duration)
        let snap = NLETimelineGeometry.snap(
            time: time,
            targets: snapTargets,
            pixelsPerSecond: pixelsPerSecond,
            enabled: nleSnaps(snappingEnabled),
            excludingKinds: [.playhead]
        )
        state.activeSnapGuide = phase == .ended ? nil : snap
        let scrubPhase: NLEScrubPhase = switch phase {
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        }
        interaction.scrub(to: snap?.snappedTime ?? time, phase: scrubPhase)
    }

    private func reorderDragGesture(
        item: NLEVideoItem,
        itemIndex: Int,
        scale: Double
    ) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("nleVideoLane"))
            .updating($isReorderPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard capabilities.canReorder, !item.isLocked else { return }
                if reorderState.start != value.startLocation {
                    reorderState.start = value.startLocation
                    reorderState.token = state.drag.begin { [reorderState] in reorderState.reset() }
                    reorderState.draggingItemID = item.id
                    reorderState.draggingFromIndex = itemIndex
                }
                guard state.drag.isLive(reorderState.token) else { return }
                let target = reorderDropTarget(forX: value.location.x, fromIndex: itemIndex, scale: scale)
                reorderState.targetItemIndex = target?.targetIndex
                reorderState.insertionX = target?.insertionX
            }
            .onEnded { value in
                guard reorderState.start != nil else { return }
                guard state.drag.isLive(reorderState.token) else { return endReorder(cancelling: true) }
                let fromIndex = reorderState.draggingFromIndex ?? itemIndex
                let target = reorderDropTarget(forX: value.location.x, fromIndex: fromIndex, scale: scale)
                endReorder(cancelling: false)
                if let toIndex = target?.targetIndex, toIndex != fromIndex {
                    interaction.reorderItem(from: fromIndex, to: toIndex)
                }
            }
    }

    private func endReorder(cancelling: Bool) {
        // After Escape another drag may own the timeline, and this one has already been put back.
        if state.drag.isLive(reorderState.token) {
            if cancelling { state.drag.cancel() } else { state.drag.finish() }
        }
        reorderState.start = nil
        reorderState.token = nil
        reorderState.reset()
    }

    /// Where Move Shot Earlier and Move Shot Later put a shot: past its nearest neighbour that can move.
    private func reorderSteps(from index: Int) -> [NLEReorderStep] {
        let earlier = items.indices.last { $0 < index && !items[$0].isLocked }
        let later = items.indices.first { $0 > index && !items[$0].isLocked }
        return [
            earlier.map { NLEReorderStep(id: "Move Shot Earlier", target: $0) },
            later.map { NLEReorderStep(id: "Move Shot Later", target: $0) },
        ].compactMap { $0 }
    }

    private func reorderDropTarget(
        forX pointerX: CGFloat,
        fromIndex: Int,
        scale: Double
    ) -> (targetIndex: Int, insertionX: CGFloat)? {
        let unlocked: [(index: Int, rect: CGRect)] = items.enumerated().compactMap { idx, candidate in
            guard !candidate.isLocked else { return nil }
            let rect = NLETimelineGeometry.rect(
                for: candidate.timeRange,
                pixelsPerSecond: pixelsPerSecond,
                height: Double(height),
                displayScale: scale
            )
            return (idx, rect)
        }
        guard unlocked.count > 1 else { return nil }
        for (pos, entry) in unlocked.enumerated() {
            if pointerX < entry.rect.midX {
                if entry.index == fromIndex || (pos > 0 && unlocked[pos - 1].index == fromIndex) {
                    return (fromIndex, entry.rect.minX)
                }
                let targetIndex = entry.index > fromIndex ? unlocked[pos - 1].index : entry.index
                return (targetIndex, entry.rect.minX)
            }
        }
        if let last = unlocked.last {
            return (last.index, last.rect.maxX)
        }
        return nil
    }

    private func reorderInsertionIndicator(atX x: CGFloat) -> some View {
        let clampedX = min(max(0, contentWidth - 2.5), max(0, x - 1.25))
        return ZStack(alignment: .top) {
            Rectangle()
                .fill(LuttyTheme.accent)
                .frame(width: 2.5, height: height)
            Circle()
                .fill(LuttyTheme.accent)
                .frame(width: 6, height: 6)
                .offset(y: -1)
            Circle()
                .fill(LuttyTheme.accent)
                .frame(width: 6, height: 6)
                .offset(y: max(0, height - 5))
        }
        .frame(width: 6, height: height)
        .offset(x: clampedX - 1.75)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func videoItemBody(
        item: NLEVideoItem,
        itemMinX: CGFloat,
        width: CGFloat,
        windowStartX: CGFloat,
        windowEndX: CGFloat,
        emphasise: Bool,
        isHoverHighlighted: Bool,
        displayedBadgesCount: Int,
        gripInsets: (leading: CGFloat, trailing: CGFloat)
    ) -> some View {
        let gapInset: CGFloat = width > 3 ? 1 : 0
        let drawWidth = max(1, width - gapInset)
        let showBadges = displayedBadgesCount > 0 && width >= 22
        let upperHeight = max(8, height - (showBadges ? badgeStripHeight : 0))

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(fillColor(for: item))

            // UX-087: diagonal hatched pattern on retained black gaps so they read unmistakably as gaps
            if item.kind == .gap {
                NLEHatchedGapPattern()
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            }

            videoItemFilmstripOverlay(
                item: item,
                itemMinX: itemMinX,
                drawWidth: drawWidth,
                windowStartX: windowStartX,
                windowEndX: windowEndX,
                showBadges: showBadges
            )

            // Speed ramp sparkline
            if let summary = item.speedSummary,
               summary.kind == .ramp,
               !summary.rampPoints.isEmpty,
               drawWidth >= 20 {
                NLESpeedRampSparkline(points: summary.rampPoints)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 3)
                    .frame(width: drawWidth, height: upperHeight)
            }

            if drawWidth >= 28 {
                videoItemHeaderRow(
                    item: item,
                    drawWidth: drawWidth,
                    upperHeight: upperHeight,
                    leadingInset: max(transitionInset(forEdgeOf: item, isLeading: true), gripInsets.leading),
                    trailingInset: max(transitionInset(forEdgeOf: item, isLeading: false), gripInsets.trailing)
                )
            }

            videoItemStatusIndicators(item: item, drawWidth: drawWidth, upperHeight: upperHeight)
            videoItemSelectionOutline(
                item: item,
                emphasise: emphasise,
                isHoverHighlighted: isHoverHighlighted
            )
        }
        .frame(width: drawWidth, height: height, alignment: .topLeading)
    }

    @ViewBuilder
    private func videoItemFilmstripOverlay(
        item: NLEVideoItem,
        itemMinX: CGFloat,
        drawWidth: CGFloat,
        windowStartX: CGFloat,
        windowEndX: CGFloat,
        showBadges: Bool
    ) -> some View {
        if capabilities.supportsFilmstripThumbnails,
           let req = item.thumbnailRequest,
           let url = req.sourceURL,
           item.kind != .gap,
           item.kind != .chapterCard,
           drawWidth >= 10 {
            filmstripCanvas(
                item: item,
                request: req,
                url: url,
                itemMinX: itemMinX,
                width: drawWidth,
                windowStartX: windowStartX,
                windowEndX: windowEndX,
                height: height
            )
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .opacity(item.isSelected ? 0.85 : 0.65)
            // Dark readability scrim so titles & bottom badges remain crisp over bright footage
            LinearGradient(
                colors: [
                    LuttyTheme.canvas.opacity(0.62),
                    LuttyTheme.canvas.opacity(0.18),
                    LuttyTheme.canvas.opacity(showBadges ? 0.72 : 0.25),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        }
    }

    private func videoItemHeaderRow(
        item: NLEVideoItem,
        drawWidth: CGFloat,
        upperHeight: CGFloat,
        leadingInset: CGFloat,
        trailingInset: CGFloat
    ) -> some View {
        // Transition markers sit over the ends of the shot, so the words keep to the space between them.
        let textWidth = drawWidth - leadingInset - trailingInset
        // Header row: title + speed/duration pill (UX-086: freeze shows its duration ONCE, no duplicate pill!)
        return HStack(spacing: 4) {
            if textWidth >= 40 {
                Text(item.title)
                    .font(LuttyTheme.captionFont.weight(item.isSelected ? .bold : .semibold))
                    .foregroundStyle(item.isSelected ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .shadow(color: LuttyTheme.canvas.opacity(0.8), radius: 1, y: 0.5)
            }
            if item.kind != .freeze, let summary = item.speedSummary, textWidth >= 30 {
                Text(summary.label)
                    .font(LuttyTheme.captionFont.weight(.semibold).monospaced())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 0.5)
                    .background(LuttyTheme.canvas.opacity(0.62), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            }
            Spacer(minLength: 2)
            if item.kind != .freeze && item.kind != .gap, textWidth >= 90 {
                Text(NLETimelineView.formatDurationShort(item.timeRange.duration))
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary.opacity(0.9))
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 0.5)
                    .background(LuttyTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            }
        }
        .padding(.leading, 4 + leadingInset)
        .padding(.trailing, 4 + trailingInset)
        .padding(.top, compact ? 2 : 3)
        .frame(width: drawWidth, height: upperHeight, alignment: .topLeading)
    }

    @ViewBuilder
    private func videoItemStatusIndicators(
        item: NLEVideoItem,
        drawWidth: CGFloat,
        upperHeight: CGFloat
    ) -> some View {
        // Per-shot override pip
        if item.hasPerShotOverride, drawWidth >= 12 {
            ZStack {
                Circle().fill(LuttyTheme.canvas.opacity(0.78)).frame(width: 7, height: 7)
                Circle().fill(LuttyTheme.primary.opacity(0.95)).frame(width: 4, height: 4)
            }
            .frame(width: drawWidth, height: upperHeight, alignment: drawWidth < 18 ? .center : .topTrailing)
            .padding(.top, drawWidth < 18 ? 0 : 2.5)
            .padding(.trailing, drawWidth < 18 ? 0 : 3)
        }

        // Lock / warning indicators
        if item.isLocked || item.hasWarning, drawWidth >= 24 {
            HStack(spacing: 2) {
                if item.isLocked {
                    Image(systemName: "lock.fill")
                        .font(LuttyTheme.captionFont.weight(.bold))
                        .foregroundStyle(LuttyTheme.primary.opacity(0.85))
                }
                if item.hasWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont.weight(.bold))
                        .foregroundStyle(LuttyTheme.warning)
                }
            }
            .padding(3)
            .frame(width: drawWidth, height: upperHeight, alignment: .bottomTrailing)
        }
    }

    @ViewBuilder
    private func videoItemSelectionOutline(
        item: NLEVideoItem,
        emphasise: Bool,
        isHoverHighlighted: Bool
    ) -> some View {
        // Hover-target highlight when hovering Delete Shot / Shot Speed (`UX-082`)
        if isHoverHighlighted {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.accent.opacity(0.18))
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(LuttyTheme.accent, lineWidth: 2)
        }

        // The selected shot keeps a bright outline: shade alone doesn't set it apart (`UX-082`, F21).
        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
            .strokeBorder(
                item.isSelected
                    ? LuttyTheme.primary
                    : (emphasise ? LuttyTheme.primary.opacity(0.45) : LuttyTheme.primary.opacity(0.16)),
                lineWidth: item.isSelected ? (emphasise ? 2.5 : 2) : 1
            )
    }

    @ViewBuilder
    private func filmstripCanvas(
        item: NLEVideoItem,
        request: NLEThumbnailRequest,
        url: URL,
        itemMinX: CGFloat,
        width: CGFloat,
        windowStartX: CGFloat,
        windowEndX: CGFloat,
        height: CGFloat
    ) -> some View {
        let localStartX = max(0, windowStartX - itemMinX)
        let localEndX = min(width, windowEndX - itemMinX)
        let visibleWidth = min(3584, max(0, localEndX - localStartX))

        if visibleWidth > 0 {
            let tiles = tileTimes(for: item, request: request, itemWidth: width)
            let loaded = filmstripLoader.thumbnails
            let urlPath = url.standardizedFileURL.path
            Canvas { context, size in
                guard !tiles.isEmpty, width > 0, size.width > 0, size.height > 0 else { return }
                let stepW = width / CGFloat(tiles.count)
                let firstIdx = max(0, Int(floor(localStartX / stepW)))
                let lastIdx = min(tiles.count - 1, Int(ceil((localStartX + size.width) / stepW)))
                guard firstIdx <= lastIdx else { return }
                for index in firstIdx...lastIdx {
                    let tile = resolvedTileSource(
                        for: item, request: request, index: index, count: tiles.count,
                        defaultURL: url, defaultPath: urlPath, sampleTime: tiles[index]
                    )
                    let key = NLEFilmstripCache.Key(urlPath: tile.urlPath, timeSeconds: tile.sampleTime, isStill: request.isStill)
                    guard let cgImage = loaded[key] else { continue }
                    let tileRect = CGRect(
                        x: CGFloat(index) * stepW - localStartX,
                        y: 0,
                        width: stepW + 0.5,
                        height: size.height
                    )
                    let resolved = context.resolve(Image(decorative: cgImage, scale: 1))
                    let imgSize = CGSize(width: cgImage.width, height: cgImage.height)
                    guard imgSize.width > 0, imgSize.height > 0 else { continue }
                    let scaleFactor = max(tileRect.width / imgSize.width, tileRect.height / imgSize.height)
                    let drawSize = CGSize(width: imgSize.width * scaleFactor, height: imgSize.height * scaleFactor)
                    let drawRect = CGRect(
                        x: tileRect.midX - drawSize.width * 0.5,
                        y: tileRect.midY - drawSize.height * 0.5,
                        width: drawSize.width,
                        height: drawSize.height
                    )
                    context.drawLayer { layerCtx in
                        layerCtx.clip(to: Path(tileRect))
                        layerCtx.draw(resolved, in: drawRect)
                    }
                }
            }
            .frame(width: visibleWidth, height: height)
            .offset(x: localStartX)
            .frame(width: width, height: height, alignment: .topLeading)
        }
    }

    private func tileTimes(for item: NLEVideoItem, request: NLEThumbnailRequest, itemWidth: CGFloat) -> [Double?] {
        if request.isStill {
            return [nil]
        }
        if request.isFreeze {
            let t = request.freezeSourceTime ?? request.sourceTimeRange.start
            let count = max(1, min(12, Int(ceil(itemWidth / tileWidth))))
            return Array(repeating: t, count: count)
        }
        let count = max(1, min(256, Int(ceil(itemWidth / tileWidth))))
        let start = request.sourceTimeRange.start
        let span = request.sourceTimeRange.duration
        guard span > 0, count > 1 else {
            return [start + span * 0.5]
        }
        return (0..<count).map { idx in
            let fraction = (Double(idx) + 0.5) / Double(count)
            return start + span * fraction
        }
    }

    private func resolvedTileSource(
        for item: NLEVideoItem,
        request: NLEThumbnailRequest,
        index: Int,
        count: Int,
        defaultURL: URL,
        defaultPath: String,
        sampleTime: Double?
    ) -> (url: URL, urlPath: String, sampleTime: Double?) {
        guard !request.isStill, !request.pictureReplacements.isEmpty, item.timeRange.duration > 0 else {
            return (defaultURL, defaultPath, sampleTime)
        }
        let fraction = (Double(index) + 0.5) / Double(max(1, count))
        let editedTime = item.timeRange.start + item.timeRange.duration * fraction
        guard let replacement = request.pictureReplacements.active(at: editedTime) else {
            return (defaultURL, defaultPath, sampleTime)
        }
        let repURL = replacement.sourceURL.standardizedFileURL
        return (repURL, repURL.path, replacement.sourceTime(forEditedTime: editedTime))
    }

    private var sourceSignature: String {
        let urls = Set(items.compactMap { $0.thumbnailRequest?.sourceURL }).map { $0.standardizedFileURL.path }.sorted()
        let repKeys = items.compactMap { $0.thumbnailRequest?.pictureReplacements.cacheKeyFragment }.filter { !$0.isEmpty }
        return (urls + repKeys).joined(separator: "|")
    }

    private func computeTileRequests(visibleRange: NLETimeRange) -> [NLEFilmstripLoader.TileRequest] {
        guard capabilities.supportsFilmstripThumbnails else { return [] }
        let scale = Double(max(1, displayScale))
        var seen: Set<NLEFilmstripCache.Key> = []
        var requests: [NLEFilmstripLoader.TileRequest] = []
        var paths: [URL: String] = [:]
        for item in items {
            guard item.kind != .gap,
                  item.kind != .chapterCard,
                  let req = item.thumbnailRequest,
                  let url = req.sourceURL else { continue }
            if !visibleRange.isEmpty && !item.timeRange.isEmpty,
               item.timeRange.intersection(with: visibleRange) == nil {
                continue
            }
            let rect = NLETimelineGeometry.rect(
                for: item.timeRange,
                pixelsPerSecond: pixelsPerSecond,
                height: Double(height),
                displayScale: scale
            )
            let w = max(2, rect.width)
            guard w >= 10 else { continue }
            let samples = tileTimes(for: item, request: req, itemWidth: w)
            let itemSpan = item.timeRange.duration
            let count = samples.count
            let urlPath = paths[url] ?? url.standardizedFileURL.path
            paths[url] = urlPath
            for (idx, sampleTime) in samples.enumerated() {
                if !visibleRange.isEmpty, itemSpan > 0, count > 1 {
                    let tileStart = item.timeRange.start + itemSpan * (Double(idx) / Double(count))
                    let tileEnd = item.timeRange.start + itemSpan * (Double(idx + 1) / Double(count))
                    if tileEnd < visibleRange.start || tileStart > visibleRange.end {
                        continue
                    }
                }
                let tile = resolvedTileSource(
                    for: item, request: req, index: idx, count: count,
                    defaultURL: url, defaultPath: urlPath, sampleTime: sampleTime
                )
                let tileReq = NLEFilmstripLoader.TileRequest(url: tile.url, urlPath: tile.urlPath, timeSeconds: tile.sampleTime,
                                                             isStill: req.isStill)
                if seen.insert(tileReq.key).inserted {
                    requests.append(tileReq)
                    if requests.count >= 160 { return requests }
                }
            }
        }
        return requests
    }

    private func tileSignature(for requests: [NLEFilmstripLoader.TileRequest]) -> Int {
        var hasher = Hasher()
        hasher.combine(sourceSignature)
        for req in requests {
            hasher.combine(req.key)
        }
        return hasher.finalize()
    }

    private func fillColor(for item: NLEVideoItem) -> Color {
        switch item.kind {
        case .gap:
            return Color.secondary.opacity(0.20)
        case .freeze:
            return LuttyTheme.guide.opacity(item.isSelected ? 0.72 : 0.36)
        case .chapterCard:
            return LuttyTheme.looksRailAccent.opacity(item.isSelected ? 0.72 : 0.42)
        case .still:
            return LuttyTheme.accent.opacity(item.isSelected ? 0.55 : 0.34)
        case .clip, .scene:
            let retimed = item.speedSummary != nil
            return LuttyTheme.accent.opacity(item.isSelected ? 0.76 : retimed ? 0.52 : 0.36)
        }
    }

    private func defaultAccessibilityLabel(for item: NLEVideoItem) -> String {
        let start = NLETimelineView.formatDurationShort(item.timeRange.start)
        let end = NLETimelineView.formatDurationShort(item.timeRange.end)
        var parts = ["\(item.title), \(start) to \(end)"]
        if let speed = item.speedSummary { parts.append(speed.label) }
        if item.hasPerShotOverride { parts.append("has per-shot overrides") }
        if !item.effects.isEmpty {
            let count = item.effects.count
            parts.append(count == 1 ? "1 effect" : "\(count) effects")
        }
        return parts.joined(separator: ", ")
    }
}

extension NLEVideoLaneView where CoverageOverlay == EmptyView, SuggestedCutsOverlay == EmptyView {
    package init(
        items: [NLEVideoItem],
        joins: [NLETransitionItem],
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat = 0,
        height: CGFloat,
        capabilities: NLETimelineCapabilities,
        compact: Bool = false,
        state: NLETimelineViewState,
        filmstripLoader: NLEFilmstripLoader,
        interaction: NLETimelineActionHandler,
        itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil
    ) {
        self.init(
            items: items,
            joins: joins,
            duration: duration,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            height: height,
            capabilities: capabilities,
            compact: compact,
            state: state,
            filmstripLoader: filmstripLoader,
            interaction: interaction,
            itemAccessibilityLabel: itemAccessibilityLabel,
            coverageOverlay: { EmptyView() },
            suggestedCutsOverlay: { EmptyView() }
        )
    }
}

// MARK: - NLESpeedRampSparkline

/// Miniature sparkline curve drawn across a speed-ramped video segment from `NLESpeedSummary.rampPoints`.
package struct NLESpeedRampSparkline: View {
    package let points: [NLESpeedRampSample]

    package var body: some View {
        Canvas { context, size in
            guard points.count >= 2, size.width > 4, size.height > 4 else { return }
            let minLog = log2(SpeedRamp.minRate)
            let maxLog = log2(SpeedRamp.maxRate)
            let span = max(0.001, maxLog - minLog)
            let sorted = points.sorted { $0.sourceFraction < $1.sourceFraction }
            var path = Path()
            for (index, sample) in sorted.enumerated() {
                let clampedRate = min(SpeedRamp.maxRate, max(SpeedRamp.minRate, sample.rate))
                let norm = (log2(clampedRate) - minLog) / span
                let pt = CGPoint(
                    x: CGFloat(sample.sourceFraction) * size.width,
                    y: size.height - CGFloat(norm) * size.height
                )
                if index == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
            context.stroke(path, with: .color(.white.opacity(0.72)), lineWidth: 1.25)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    package init(points: [NLESpeedRampSample]) {
        self.points = points
    }
}

// MARK: - NLEHatchedGapPattern & NLEFileWideEffectHeadStrip

/// Diagonal hatched background for retained black timeline gaps (`UX-087`).
private struct NLEHatchedGapPattern: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 8
            var stripes = Path()
            var x: CGFloat = -size.height
            while x < size.width + size.height {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += step
            }
            context.stroke(stripes, with: .color(LuttyTheme.secondary.opacity(0.28)), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// File-wide effects cluster rendered ONCE at the Video lane head (`UX-084`, `UX-243`).
/// Style layers appear top-first with `1 / 2 / 3` numerals matching `Style Layers`; at compact
/// or narrow widths collapses cleanly to `"N effects"` opening the full popover.
private struct NLEFileWideEffectHeadStrip: View {
    let badges: [NLEEffectBadge]
    let availableWidth: CGFloat
    let compact: Bool
    let canToggleBypass: Bool
    let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    @StateObject private var popoverPresented = BoolBox(false)

    var body: some View {
        let styleBadges = badges.filter { $0.category == .style }
        let useCollapsedSummary = compact || availableWidth < 180
        if useCollapsedSummary {
            Button {
                popoverPresented.value.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                    Text(badges.count == 1 ? "1 effect" : "\(badges.count) effects")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 6)
                .frame(height: compact ? 14 : 16)
                .background(LuttyTheme.raised.opacity(0.92), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(NLEEffectBadgeStrip.showEffectsTitle(count: badges.count))
            .optionTooltip(NLEEffectBadgeStrip.showEffectsTitle(count: badges.count),
                           detail: "These change the whole file. Open one, or turn it off and on.")
            .popover(isPresented: $popoverPresented.value, arrowEdge: .bottom) {
                NLEEffectOverflowPopover(
                    title: "File Effects (\(badges.count))",
                    badges: badges,
                    styleIndices: styleIndexMap(styleBadges),
                    canToggleBypass: canToggleBypass
                ) { badge, optionHeld in
                    popoverPresented.value = false
                    onSelectBadge(badge, optionHeld)
                }
            }
        } else {
            NLEEffectBadgeStrip(
                badges: badges,
                availableWidth: availableWidth,
                compact: compact,
                canToggleBypass: canToggleBypass,
                styleIndices: styleIndexMap(styleBadges),
                onSelectBadge: onSelectBadge
            )
        }
    }

    private func styleIndexMap(_ styleBadges: [NLEEffectBadge]) -> [String: Int] {
        guard styleBadges.count > 1 else { return [:] }
        var map: [String: Int] = [:]
        for (idx, badge) in styleBadges.enumerated() {
            map[badge.id] = idx + 1
        }
        return map
    }
}
