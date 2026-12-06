import AppKit
import LuttyCore
import SwiftUI

/// The one tray at the bottom of the left-hand column on every tab: transport and lanes, then the media selector.
/// `WorkspaceView` creates it once, outside the per-tab content, so its identity, scroll position and the
/// playhead it shows survive every tab switch. Its transport drives the selected clip, or the Unify storyboard
/// while Unify is open; its selector's click follows `TraySelectorRole`.
///
/// On the tabs that show the preview, the clip's transport row ends with the preview's controls
/// (`PreviewControls`), next to Grab Frame. A still's controls have a row of their own in `WorkspaceColumnHost`.
///
/// The lanes and the media selector hide and show the same way, from one place: the Timeline and Media toggles at
/// the left end of the window's status line (`Workspace.statusToggles`). A hidden region takes no room, and the
/// lanes keep the column's full width.
@MainActor
struct WorkspaceTray: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout
    /// Available column width supplied by `WorkspaceView` so timeline headers scale responsively at narrow widths (`B-B1`).
    var columnWidth: CGFloat? = nil
    /// Hosting window height supplied by `WorkspaceView` so Compact/Standard timeline height matches `PreviewLayout` exactly (`B-B1`).
    var windowHeight: CGFloat? = nil

    /// Width of the media selector's control column at its left edge.
    static let edgeColumnWidth: CGFloat = 30
    /// A cell in that column: one icon, short enough for its four to fit the strip.
    static let edgeCellSize = CGSize(width: edgeColumnWidth, height: 24)
    /// Space between the last control of a row and the column's right edge.
    static let rowTrailingInset: CGFloat = 6

    /// Fixed heights for transient tray banners/pills/traces shared with `PreviewLayout` (`B-B1`).
    static let multiOfferBannerHeight: CGFloat = 24
    static let multiReasonBannerHeight: CGFloat = 22
    static let shotSuggestionsPillHeight: CGFloat = 28
    static let hiddenEditsTraceHeight: CGFloat = 24

    struct TimelineMetrics {
        let isCompact: Bool
        let hasOverlays: Bool
        let showsMoments: Bool
        let rulerHeight: CGFloat
        let momentsHeight: CGFloat
        let overlaysHeight: CGFloat
        let videoHeight: CGFloat
        let audioHeight: CGFloat

        var totalHeight: CGFloat {
            rulerHeight + momentsHeight + overlaysHeight + videoHeight + audioHeight
        }
    }

    static func timelineMetrics(
        for workspace: Workspace,
        windowHeight: CGFloat,
        showsMoments: Bool
    ) -> TimelineMetrics {
        let hasOverlays = !workspace.grade.textOverlays.isEmpty
        let rulerHeight: CGFloat = 26
        let momentsHeight: CGFloat = showsMoments ? 28 : 0
        let overlayRowCount: Int
        if hasOverlays {
            let totalDuration = max(0, workspace.duration)
            let bounds = NLETimeRange(start: 0, end: totalDuration)
            let overlayItems = workspace.grade.textOverlays.map { overlay in
                let range: NLETimeRange = if overlay.start == nil && overlay.end == nil {
                    bounds
                } else {
                    NLETimeRange(start: overlay.start ?? 0, end: overlay.end ?? totalDuration).clamped(to: bounds)
                }
                return NLEOverlayItem(
                    id: "overlay:\(overlay.id.uuidString)",
                    title: overlay.content,
                    timeRange: range,
                    category: .textOverlay,
                    isSelected: workspace.selectedTextOverlay == overlay.id,
                    isEnabled: overlay.enabled
                )
            }
            overlayRowCount = max(1, NLEOverlayLaneLayout.assignRows(items: overlayItems, maxRows: 2).rowCount)
        } else {
            overlayRowCount = 0
        }
        let overlaysHeight: CGFloat = hasOverlays ? (overlayRowCount > 1 ? 34 : 22) : 0
        // UX-089: Video and Audio lane heights remain comfortable standard heights (Compact Timeline retired).
        let videoHeight: CGFloat = 58
        let audioHeight: CGFloat = 48
        return TimelineMetrics(
            isCompact: false,
            hasOverlays: hasOverlays,
            showsMoments: showsMoments,
            rulerHeight: rulerHeight,
            momentsHeight: momentsHeight,
            overlaysHeight: overlaysHeight,
            videoHeight: videoHeight,
            audioHeight: audioHeight
        )
    }

    /// Exact clip-lanes height needed by `WorkspaceTrayTimelineStack`, shared with `WorkspaceView` so `PreviewLayout`
    /// reserves the exact height and never clips the tray (`B-B1`).
    static func requiredTimelineLanesHeight(
        for workspace: Workspace,
        windowHeight: CGFloat,
        showsMoments: Bool
    ) -> CGFloat {
        timelineMetrics(for: workspace, windowHeight: windowHeight, showsMoments: showsMoments).totalHeight
    }

    /// Exact extra tray height needed for active transient rows (`MultiEntryOfferBanner`, `multiPreviewSingleReason`,
    /// `ShotSuggestionsReviewPill`, `TimelineHiddenEditsTrace`), shared with `WorkspaceView` (`B-B1`).
    static func requiredExtraTrayHeight(for workspace: Workspace, showsLanes: Bool) -> CGFloat {
        let regions = workspace.columnRegions
        guard regions.transport == .clip else { return 0 }
        var extra: CGFloat = 0
        if regions.controlsPlacement == .clipTransport {
            if workspace.showsMultiEntryOfferBanner {
                extra += multiOfferBannerHeight
            } else if workspace.layout.arrangement == .multi && !workspace.multiPreviewEffective {
                extra += multiReasonBannerHeight
            }
        }
        if workspace.isVideo,
           workspace.shots.suggestions?.source == workspace.selection,
           workspace.shots.phase == .idle {
            extra += shotSuggestionsPillHeight
        }
        if !showsLanes && workspace.isVideo && workspace.grade.timeline.hasEdits {
            extra += hiddenEditsTraceHeight
        }
        return extra
    }

    var body: some View {
        let resolvedWindowHeight = windowHeight ?? (NSApp.mainWindow?.frame.height ?? 900)
        VStack(spacing: 0) {
            switch layout.transport {
            case .clip:
                // Clean view-only transport row (`UX-025`, `UX-026`, `UX-027`, `B-B2`):
                // Playback (`TransportView`) | View-only `PreviewControls`. File actions & External Display live in `StagePreviewTopStrip`.
                ViewThatFits(in: .horizontal) {
                    transportRow(compactTransport: false, foldPreviewChrome: false, minimumScrubWidth: TimelineControl.comfortableWidth)
                    transportRow(compactTransport: true, foldPreviewChrome: false, minimumScrubWidth: TimelineControl.comfortableWidth)
                    transportRow(compactTransport: true, foldPreviewChrome: true, minimumScrubWidth: TimelineControl.comfortableWidth)
                    transportRow(compactTransport: true, foldPreviewChrome: true, minimumScrubWidth: 44)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .frame(maxWidth: .infinity)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")

                if layout.controlsPlacement == .clipTransport {
                    if workspace.showsMultiEntryOfferBanner {
                        MultiEntryOfferBanner(workspace: workspace)
                            .frame(maxWidth: .infinity, minHeight: Self.multiOfferBannerHeight, maxHeight: Self.multiOfferBannerHeight)
                            .background(LuttyTheme.rail)
                    } else if workspace.layout.arrangement == .multi && !workspace.multiPreviewEffective {
                        Text(workspace.multiPreviewSingleReason)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: Self.multiReasonBannerHeight, maxHeight: Self.multiReasonBannerHeight, alignment: .leading)
                            .padding(.horizontal, TimelineLaneLayout.inset)
                            .background(LuttyTheme.rail)
                    }
                }

                // UX-283: pending shot suggestions review pill with Sensitivity selector & empty-result guidance.
                if workspace.isVideo,
                   workspace.shots.suggestions?.source == workspace.selection,
                   workspace.shots.phase == .idle {
                    ShotSuggestionsReviewPill(workspace: workspace, nleState: workspace.nleTimelineState)
                        .frame(height: Self.shotSuggestionsPillHeight)
                }

                // Hidden lanes leave the transport row alone; UX-090 keeps a one-line trace when the clip has timeline edits.
                if layout.showsLanes {
                    WorkspaceTrayTimelineStack(
                        workspace: workspace,
                        layout: layout,
                        nleState: workspace.nleTimelineState,
                        availableWidth: columnWidth,
                        windowHeight: resolvedWindowHeight
                    )
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.timeline")
                } else if workspace.isVideo && workspace.grade.timeline.hasEdits {
                    TimelineHiddenEditsTrace(workspace: workspace)
                        .frame(height: Self.hiddenEditsTraceHeight)
                }
            case .storyboard:
                UnifyTransport(unify: workspace.unify)
                    .accessibilityIdentifier("lutty.tray.transport")
                    .devLabel("UnifyTransport", row: 1)
            case .composite:
                CompositeTransportBar(
                    composite: workspace.record.composite,
                    playback: workspace.record.composite.playback
                )
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .frame(maxWidth: .infinity)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                .devLabel("CompositeTransportBar", row: 1)
                if layout.showsLanes {
                    CompositeTimeline(
                        composite: workspace.record.composite,
                        nleState: workspace.compositeNLETimelineState
                    )
                    .frame(height: layout.lanesHeight, alignment: .top)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.timeline")
                    .devLabel("CompositeTimeline", row: 1)
                }
            case .recordReview:
                RecordReviewTransportBar(
                    record: workspace.record,
                    controller: workspace.record.reviewPlayback
                )
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .frame(maxWidth: .infinity)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                .devLabel("RecordReviewTransportBar", row: 1)
                if layout.showsLanes {
                    RecordReviewCueStrip(
                        record: workspace.record,
                        controller: workspace.record.reviewPlayback
                    )
                    .frame(height: layout.lanesHeight, alignment: .top)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.timeline")
                    .devLabel("RecordReviewCueStrip", row: 1)
                }
            case .none:
                EmptyView()
            }
            // The strip and grid take the height `PreviewLayout` gives them; a hidden selector takes none. The
            // grid's drag handle measures against the whole column, and the canvas above keeps its minimum.
            if layout.showsSelector {
                MediaSelector(workspace: workspace, height: layout.filmstripHeight, columnHeight: layout.columnHeight,
                              maximumGridHeight: layout.maximumGridHeight)
                    .frame(height: layout.filmstripHeight)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.mediaSelector")
                    .devLabel("MediaSelector", row: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transport and media")
        .accessibilityIdentifier("lutty.tray")
    }

    /// View-only transport row (`UX-025`, `UX-026`, `UX-027`, `B-B2`):
    /// Playback (`TransportView`) | View-only Preview controls (`PreviewControls`).
    /// File-acting controls (`Moments`, `Save Frame`, `Enhance`, `AI Clean Up`) and External Display live in `StagePreviewTopStrip`.
    private func transportRow(
        compactTransport: Bool,
        foldPreviewChrome: Bool,
        minimumScrubWidth: CGFloat
    ) -> some View {
        HStack(spacing: 6) {
            TransportView(
                workspace: workspace,
                compact: compactTransport,
                lanesShown: layout.showsLanes,
                minimumScrubWidth: minimumScrubWidth
            )
            .devLabel("TransportView", row: 1)
            if layout.controlsPlacement == .clipTransport {
                PreviewControls(
                    workspace: workspace,
                    foldPreviewChrome: foldPreviewChrome,
                    showsVideoFileActions: false
                )
                .devLabel("PreviewControls", row: 1)
            }
        }
        .padding(.trailing, Self.rowTrailingInset)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
    }
}

// MARK: - Hidden-Edits Trace (UX-090) & Shot Suggestions Review Pill (UX-283)

/// One-line trace shown when timeline lanes are hidden on a video clip that has timeline edits (`UX-090`).
@MainActor
private struct TimelineHiddenEditsTrace: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let segments = workspace.timelineSegments
        let cutCount = max(0, segments.filter { !$0.isGap && !$0.isFreeze }.count - 1)
        let freezeCount = segments.filter(\.isFreeze).count
        let editedText = SingleClipShotNaming.durationSeconds(workspace.duration)
        var parts: [String] = ["Timeline hidden"]
        if cutCount > 0 {
            parts.append(cutCount == 1 ? "1 cut" : "\(cutCount) cuts")
        }
        if freezeCount > 0 {
            parts.append(freezeCount == 1 ? "1 freeze" : "\(freezeCount) freezes")
        }
        parts.append("\(editedText) edited")

        return HStack(spacing: 8) {
            Image(systemName: "timeline.selection")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
            Text(parts.joined(separator: " · "))
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            Text("—")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
            Button("Show") {
                workspace.showLayoutRegion(.lanes)
            }
            .buttonStyle(.plain)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.accent)
            .accessibilityLabel("Show Timeline")
            Spacer(minLength: 4)
        }
        .padding(.horizontal, TimelineLaneLayout.inset)
        .padding(.vertical, 4)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider.opacity(0.6)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.timelineHiddenTrace")
    }
}

/// Floating review pill shown above the timeline while shot-detection results are pending (`UX-283`).
@MainActor
private struct ShotSuggestionsReviewPill: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        let visible = workspace.visibleShotSuggestions
        let count = visible.count
        HStack(spacing: 8) {
            Image(systemName: "scissors.badge.ellipsis")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.accent)
            if count > 0 {
                Text(count == 1 ? "1 cut found" : "\(count) cuts found")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Button("Accept All") {
                    workspace.acceptAllShotSuggestions()
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .font(LuttyTheme.captionFont)
                Button("Dismiss") {
                    workspace.dismissShotSuggestions()
                }
                .buttonStyle(LuttyButtonStyle())
                .font(LuttyTheme.captionFont)
            } else {
                Text("No shot changes found. Try")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Button("High Sensitivity") {
                    workspace.rethresholdShotSuggestions(to: .high)
                }
                .buttonStyle(.plain)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.accent)
                Text("or split by hand (B)")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Button("Dismiss") {
                    workspace.dismissShotSuggestions()
                }
                .buttonStyle(LuttyButtonStyle())
                .font(LuttyTheme.captionFont)
            }
            Spacer(minLength: 4)
            Menu {
                Text("Sensitivity")
                ForEach(NLEShotSensitivity.allCases) { level in
                    Button {
                        workspace.rethresholdShotSuggestions(to: level)
                    } label: {
                        if nleState.shotSensitivity == level {
                            Label(level.title, systemImage: "checkmark")
                        } else {
                            Text(level.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(nleState.shotSensitivity.title)
                        .font(LuttyTheme.captionFont)
                    Image(systemName: "ellipsis.circle")
                        .font(LuttyTheme.captionFont)
                }
                .foregroundStyle(LuttyTheme.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Shot detection sensitivity: Low, Balanced or High. Re-thresholds immediately without rescanning.")
            .accessibilityLabel("Shot detection sensitivity")
        }
        .padding(.horizontal, TimelineLaneLayout.inset)
        .padding(.vertical, 4)
        .background(LuttyTheme.raised.opacity(0.65))
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.shotSuggestionsPill")
    }
}

// MARK: - Single-Clip NLE Tray Timeline Stack

/// Synchronized 3-column single-clip NLE timeline mounted inside `WorkspaceTray` when `layout.showsLanes`.
///
/// Supports Compact and Standard height classes (`UX-243`), stable non-shrinking Video/Audio headers (`UX-089`),
/// safe UXP-12 gestures (`UX-081`), difference-only shot badges (`UX-084`), edge trimming & cut healing (`UX-080`),
/// and overlapping draggable Text bars (`UX-091`).
@MainActor
private struct WorkspaceTrayTimelineStack: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout
    @ObservedObject var nleState: NLETimelineViewState
    let availableWidth: CGFloat?
    let windowHeight: CGFloat

    @StateObject private var filmstripLoader = NLEFilmstripLoader()
    @StateObject private var pinchState = NLEPinchGestureState()
    @FocusState private var timelineFocused: Bool

    var body: some View {
        let metrics = WorkspaceTray.timelineMetrics(
            for: workspace,
            windowHeight: windowHeight,
            showsMoments: layout.showsMomentsLane
        )
        let isCompact = metrics.isCompact
        let hasOverlays = metrics.hasOverlays
        let showsMoments = metrics.showsMoments
        let hasCuts = workspace.timelineSegments.count > 1

        let rulerHeight = metrics.rulerHeight
        let momentsHeight = metrics.momentsHeight
        let overlaysHeight = metrics.overlaysHeight
        let videoHeight = metrics.videoHeight
        let audioHeight = metrics.audioHeight
        let totalHeight = metrics.totalHeight

        let snapshot = workspace.nleTimelineSnapshot(playheadTime: 0)
        let interaction = workspace.makeNLETimelineInteraction()
        let snapTargets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: false)
        let showingConform = workspace.isHighFPSConformEligible
        let leadingWidth = TimelineLaneLayout.leadingWidth(
            hasCuts: hasCuts,
            showingConformChip: showingConform,
            availableWidth: availableWidth
        )
        let trailingWidth = TimelineLaneLayout.trailingWidth(
            showingConformChip: showingConform,
            hasCuts: hasCuts,
            availableWidth: availableWidth
        )
        let segments = workspace.timelineSegments
        let suggestions = workspace.visibleShotSuggestions

        let videoLane = snapshot.lane(for: .video)
        let videoItems: [NLEVideoItem] = videoLane?.items.compactMap { item in
            if case .video(let video) = item { return video }
            return nil
        } ?? []
        let videoJoins: [NLETransitionItem] = videoLane?.joins ?? []
        let freezeSilentSpans: [NLETimeRange] = videoItems
            .filter { $0.kind == .freeze }
            .map(\.timeRange)

        let audioItems: [NLEAudioItem] = snapshot.lane(for: .audio)?.items.compactMap { item in
            if case .audio(let audio) = item { return audio }
            return nil
        } ?? []

        let overlayItems: [NLEOverlayItem] = snapshot.lane(for: .overlays)?.items.compactMap { item in
            if case .overlay(let overlay) = item { return overlay }
            return nil
        } ?? []

        let momentActions = MomentsLaneActions(
            select: workspace.selectMoment,
            seek: { workspace.scrub(to: $0, precise: true) },
            add: workspace.addMoment,
            setBounds: workspace.setMomentBounds,
            remove: workspace.removeMoment,
            dismiss: workspace.dismissMoment,
            keep: workspace.keepMoment,
            cutToMoment: workspace.cutToMoment,
            markerFocusChanged: { workspace.momentMarkerFocused = $0 }
        )

        let upperRailHeight = max(0, totalHeight - audioHeight)

        HStack(alignment: .top, spacing: TimelineLaneLayout.columnSpacing) {
            // 1. Sleek vertical LHS icon rail (~54 pt, matching MediaSelector's left edge)
            VStack(alignment: .center, spacing: 0) {
                VStack(alignment: .center, spacing: 0) {
                    NLEZoomToolbarControls(
                        state: nleState,
                        duration: workspace.duration,
                        frameRate: snapshot.frameRate,
                        canZoom: snapshot.capabilities.canZoom,
                        canSnap: snapshot.capabilities.canSnap,
                        compact: true,
                        verticalGrid: true,
                        anchorTimeProvider: { workspace.playhead }
                    )

                    Rectangle()
                        .fill(LuttyTheme.divider)
                        .frame(width: 28, height: 1)
                        .padding(.vertical, 2)
                        .accessibilityHidden(true)

                    if showsMoments || hasOverlays {
                        HStack(spacing: 2) {
                            if showsMoments {
                                WorkspaceTrayMomentsLeading(workspace: workspace, actions: momentActions)
                            }
                            if hasOverlays {
                                WorkspaceTrayAddTextButton {
                                    // UX-089: Add Text creates a title selected at the playhead without switching tabs.
                                    workspace.addTextOverlay(.openingTitle)
                                }
                            }
                        }
                        .frame(width: 52, height: 18, alignment: .center)

                        Rectangle()
                            .fill(LuttyTheme.divider)
                            .frame(width: 28, height: 1)
                            .padding(.vertical, 2)
                            .accessibilityHidden(true)
                    }

                    TimelineEditorLeadingControls(workspace: workspace, compact: true)

                    Spacer(minLength: 0)
                }
                .frame(width: leadingWidth, height: upperRailHeight, alignment: .top)

                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(width: 28, height: 1)
                    .accessibilityHidden(true)

                AudioTimelineLeadingControls(workspace: workspace, compact: true)
                    .frame(width: leadingWidth, height: max(0, audioHeight - 1), alignment: .center)
            }
            .frame(width: leadingWidth, height: totalHeight, alignment: .top)
            .clipped()

            // 2. Center synchronized horizontal ScrollView with continuous playhead
            GeometryReader { proxy in
                let viewportWidth = max(1, proxy.size.width)
                let pps = nleState.effectivePixelsPerSecond(
                    duration: workspace.duration,
                    viewportWidth: viewportWidth,
                    frameRate: snapshot.frameRate
                )
                let contentWidth = nleState.contentWidth(
                    duration: workspace.duration,
                    viewportWidth: viewportWidth,
                    frameRate: snapshot.frameRate
                )
                let window = nleState.visibleXWindow(
                    contentWidth: contentWidth,
                    viewportWidth: viewportWidth,
                    overscanPoints: 256
                )
                let hasVideoBadges = videoItems.contains { !$0.shotOnlyEffects.isEmpty }
                let suggestionHeight = hasVideoBadges
                    ? max(8, videoHeight - (isCompact ? NLETimelineLayout.compactBadgeStripHeight : NLETimelineLayout.standardBadgeStripHeight))
                    : videoHeight

                ScrollView(.horizontal, showsIndicators: !nleState.isFitted) {
                    ZStack(alignment: .topLeading) {
                        NLEHorizontalScrollBridge(
                            state: nleState,
                            pendingScrollOffset: nleState.pendingScrollOffset
                        )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                        VStack(spacing: 0) {
                            WorkspaceTrayRulerTrack(
                                workspace: workspace,
                                frameRate: snapshot.frameRate,
                                pixelsPerSecond: pps,
                                contentWidth: contentWidth,
                                viewportWidth: viewportWidth,
                                height: rulerHeight,
                                beatGrid: snapshot.beatGrid,
                                snapTargets: snapTargets,
                                snappingEnabled: nleState.snappingEnabled && snapshot.capabilities.canSnap,
                                canScrub: snapshot.capabilities.canScrub,
                                state: nleState,
                                interaction: interaction
                            )

                            if showsMoments {
                                WorkspaceTrayMomentsTrack(
                                    workspace: workspace,
                                    actions: momentActions,
                                    pixelsPerSecond: pps,
                                    width: contentWidth,
                                    rowHeight: momentsHeight
                                )
                                .devLabel("MomentsLane")
                            }

                            if hasOverlays {
                                NLEOverlayLaneView(
                                    items: overlayItems,
                                    duration: workspace.duration,
                                    pixelsPerSecond: pps,
                                    contentWidth: contentWidth,
                                    height: overlaysHeight,
                                    compact: isCompact,
                                    snapTargets: snapTargets,
                                    snappingEnabled: nleState.snappingEnabled && snapshot.capabilities.canSnap,
                                    state: nleState,
                                    onSelectItem: { id in
                                        timelineFocused = true
                                        interaction.selectItem(id: id)
                                    },
                                    onMoveOverlay: { id, delta in
                                        interaction.moveOverlay(id: id, delta: delta)
                                    },
                                    onTrimOverlay: { id, edge, delta in
                                        interaction.trimOverlay(id: id, edge: edge, delta: delta)
                                    },
                                    itemNativeMenu: { overlay in
                                        textOverlayNativeMenu(for: overlay)
                                    }
                                )
                            }

                            NLEVideoLaneView(
                                items: videoItems,
                                joins: videoJoins,
                                duration: workspace.duration,
                                pixelsPerSecond: pps,
                                contentWidth: contentWidth,
                                viewportWidth: viewportWidth,
                                height: videoHeight,
                                capabilities: snapshot.capabilities,
                                compact: isCompact,
                                singleClipDifferenceBadges: true,
                                fileWideEffects: snapshot.fileWideEffects,
                                snapTargets: snapTargets,
                                snappingEnabled: nleState.snappingEnabled && snapshot.capabilities.canSnap,
                                emptyLaneHint: "Drag the ends to trim · Split (B) to cut · drag a cut to move it",
                                state: nleState,
                                filmstripLoader: filmstripLoader,
                                interaction: interaction,
                                itemAccessibilityLabel: { item in
                                    if let uuid = item.segmentUUID,
                                       let seg = segments.first(where: { $0.id == uuid }) {
                                        return TimelineEditor.sectionLabel(seg, in: workspace)
                                    }
                                    return item.title
                                },
                                onBodySingleClick: { laneX in
                                    timelineFocused = true
                                    let scale = CGFloat(pps)
                                    if let suggestion = ShotSuggestionTicks.hit(CGFloat(laneX), in: suggestions, scale: scale) {
                                        workspace.selectShotSuggestion(suggestion)
                                    } else {
                                        let t = NLETimelineGeometry.time(forX: laneX, pixelsPerSecond: pps, duration: workspace.duration)
                                        if let segment = TimelineSegment.containing(t, in: segments) {
                                            // UX-082: click selects the shot and moves playhead to the click point.
                                            workspace.selectedTimelineSegment = segment.id
                                            workspace.nleTimelineState.selectedTransitionID = nil
                                            workspace.scrub(to: t, precise: true)
                                        }
                                    }
                                },
                                onBodyDoubleClickItem: { item in
                                    timelineFocused = true
                                    if let uuid = item.segmentUUID,
                                       let seg = segments.first(where: { $0.id == uuid }) {
                                        workspace.selectTimelineSegment(seg)
                                        if seg.isFreeze {
                                            // UX-081 / UX-086: double-clicking a freeze opens Freeze Length popover.
                                            workspace.showingSegmentSpeedPopover = true
                                        } else {
                                            // UX-081: double-clicking a shot selects and zooms to it (NEVER deletes!).
                                            nleState.zoomToRange(
                                                item.timeRange,
                                                duration: workspace.duration,
                                                viewportWidth: viewportWidth,
                                                frameRate: snapshot.frameRate
                                            )
                                        }
                                    }
                                },
                                itemNativeMenu: { item in
                                    if let uuid = item.segmentUUID,
                                       let seg = segments.first(where: { $0.id == uuid }) {
                                        return ShotContextMenuItems.nsMenu(workspace: workspace, segment: seg)
                                    }
                                    return EmptyTimelineLaneContextMenuItems.nsMenu(workspace: workspace, nleState: nleState)
                                },
                                emptyLaneNativeMenu: {
                                    EmptyTimelineLaneContextMenuItems.nsMenu(workspace: workspace, nleState: nleState)
                                },
                                coverageOverlay: {
                                    if workspace.duration > 0 {
                                        let scale = CGFloat(pps)
                                        ZStack(alignment: .topLeading) {
                                            if let coverage = workspace.smartMaskTimelineCoverage {
                                                SmartMaskTimelineCoverageBar(
                                                    coverage: coverage,
                                                    width: contentWidth,
                                                    scale: scale,
                                                    windowStartX: window.startX,
                                                    windowWidth: window.width
                                                )
                                            } else if let depthCoverage = workspace.depthTimelineCoverage, !depthCoverage.spans.isEmpty {
                                                DepthTimelineCoverageBar(
                                                    coverage: depthCoverage,
                                                    width: contentWidth,
                                                    scale: scale,
                                                    windowStartX: window.startX,
                                                    windowWidth: window.width
                                                )
                                            }
                                            if let depthCoverage = workspace.depthTimelineCoverage, !depthCoverage.keyframes.isEmpty {
                                                DepthFocusKeyframeMarkers(
                                                    keyframes: depthCoverage.keyframes,
                                                    width: contentWidth,
                                                    height: videoHeight,
                                                    scale: scale,
                                                    bottomInset: hasVideoBadges ? (isCompact ? NLETimelineLayout.compactBadgeStripHeight : NLETimelineLayout.standardBadgeStripHeight) : 0,
                                                    windowStartX: window.startX,
                                                    windowWidth: window.width
                                                )
                                            }
                                        }
                                    }
                                },
                                suggestedCutsOverlay: {
                                    if workspace.duration > 0, !suggestions.isEmpty {
                                        ShotSuggestionTicks(
                                            workspace: workspace,
                                            suggestions: suggestions,
                                            scale: CGFloat(pps),
                                            height: suggestionHeight
                                        )
                                    }
                                }
                            )
                            .devLabel("TimelineEditor")

                            NLEAudioLaneView(
                                items: audioItems,
                                duration: workspace.duration,
                                pixelsPerSecond: pps,
                                contentWidth: contentWidth,
                                viewportWidth: viewportWidth,
                                height: audioHeight,
                                snapTargets: snapTargets,
                                snappingEnabled: nleState.snappingEnabled && snapshot.capabilities.canSnap,
                                canScrub: snapshot.capabilities.canScrub,
                                compact: isCompact,
                                canToggleBypass: snapshot.capabilities.canToggleEffectBypass,
                                silentSpans: freezeSilentSpans,
                                showsSourceTag: true,
                                laneNativeMenu: {
                                    audioLaneNativeMenu()
                                },
                                state: nleState,
                                interaction: interaction
                            )
                            .devLabel("AudioTimeline")
                        }

                        WorkspaceTrayPlayheadOverlay(
                            workspace: workspace,
                            nleState: nleState,
                            pixelsPerSecond: pps,
                            contentWidth: contentWidth,
                            viewportWidth: viewportWidth,
                            frameRate: snapshot.frameRate,
                            height: totalHeight
                        )
                    }
                    .frame(width: contentWidth, height: totalHeight, alignment: .topLeading)
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            guard snapshot.capabilities.canZoom, workspace.duration > 0 else { return }
                            if pinchState.basePPS == nil {
                                pinchState.basePPS = nleState.effectivePixelsPerSecond(
                                    duration: workspace.duration,
                                    viewportWidth: viewportWidth,
                                    frameRate: snapshot.frameRate
                                )
                            }
                            if let base = pinchState.basePPS {
                                nleState.setZoom(
                                    scaleFactor: Double(value),
                                    basePPS: base,
                                    duration: workspace.duration,
                                    viewportWidth: viewportWidth,
                                    frameRate: snapshot.frameRate,
                                    anchorTime: nleState.hoveredTime ?? workspace.playhead
                                )
                            }
                        }
                        .onEnded { _ in
                            pinchState.basePPS = nil
                        }
                )
                .onAppear {
                    if abs(nleState.lastViewportWidth - viewportWidth) > 0.5 {
                        nleState.lastViewportWidth = viewportWidth
                    }
                }
                .onChange(of: viewportWidth) { _, nextWidth in
                    if abs(nleState.lastViewportWidth - nextWidth) > 0.5 {
                        nleState.lastViewportWidth = nextWidth
                    }
                }
            }
            .frame(height: totalHeight)

            // 3. Sleek vertical trailing controls column (~42 pt; Compact Timeline button retired)
            VStack(alignment: .center, spacing: 0) {
                Color.clear
                    .frame(width: trailingWidth, height: rulerHeight)
                    .accessibilityHidden(true)

                if showsMoments {
                    WorkspaceTrayMomentsTrailing(workspace: workspace, actions: momentActions)
                        .frame(width: trailingWidth, height: momentsHeight, alignment: .center)
                }

                if hasOverlays {
                    let count = workspace.grade.textOverlays.count
                    let titleText = count == 1 ? "1 title" : "\(count) titles"
                    Text("\(count)")
                        .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: trailingWidth, height: overlaysHeight, alignment: .center)
                        .accessibilityLabel(titleText)
                        .help(titleText)
                }

                TimelineEditorTrailingControls(workspace: workspace, nleState: nleState, compact: true)
                    .frame(width: trailingWidth, height: videoHeight, alignment: .center)

                AudioTimelineTrailingControls(workspace: workspace, compact: true)
                    .frame(width: trailingWidth, height: audioHeight, alignment: .center)
            }
            .frame(width: trailingWidth, alignment: .center)
            .clipped()
        }
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .frame(height: totalHeight, alignment: .top)
        .overlay {
            // UX-082: visible keyboard focus ring when timeline owns Delete / Escape
            if timelineFocused {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(LuttyTheme.accent.opacity(0.65), lineWidth: 1.5)
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($timelineFocused)
        .onKeyPress(.escape) {
            // UX-082: Escape clears timeline selection first, then clears timeline focus.
            if workspace.selectedTimelineSegment != nil
                || nleState.selectedTransitionID != nil
                || workspace.selectedMomentID != nil {
                workspace.selectedTimelineSegment = nil
                nleState.selectedTransitionID = nil
                workspace.selectedMomentID = nil
                return .handled
            }
            if timelineFocused {
                timelineFocused = false
                return .handled
            }
            return .ignored
        }
        .onChange(of: workspace.selection) { _, _ in
            nleState.fitToView()
            nleState.activeSnapGuide = nil
            nleState.activeTrimTooltip = nil
            nleState.selectedTransitionID = nil
            nleState.highlightedItemID = nil
        }
        .onDisappear {
            filmstripLoader.cancelAll()
        }
    }

    private func textOverlayNativeMenu(for overlay: NLEOverlayItem) -> NSMenu? {
        let raw = overlay.id.hasPrefix("overlay:") ? String(overlay.id.dropFirst("overlay:".count)) : overlay.id
        guard let uuid = UUID(uuidString: raw) else { return nil }
        return TextOverlayMenu(workspace: workspace, overlayID: uuid) {
            workspace.selectedTextOverlay = uuid
            workspace.page = .text
        }.nsMenu()
    }

    private func audioLaneNativeMenu() -> NSMenu {
        let edits = workspace.grade.audio
        let hasAudio = workspace.audioChannelCount > 0
        let menu = LuttyNativeMenu.menu(title: "Audio")
        LuttyNativeMenu.addItem(
            to: menu,
            title: edits.muted ? "Unmute Audio" : "Mute Audio",
            symbol: edits.muted ? "speaker.wave.2" : "speaker.slash",
            enabled: hasAudio && !edits.removed
        ) {
            var next = workspace.grade
            next.audio.muted.toggle()
            workspace.edit(next.audio.muted ? "Mute Audio" : "Unmute Audio", scope: .audio, grade: next)
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(
            to: menu,
            title: edits.removed ? "Restore Audio Track" : "Remove Audio Track",
            symbol: edits.removed ? "arrow.uturn.backward" : "trash",
            enabled: hasAudio,
            toolTip: "Exports without an audio track. ⌘Z restores it."
        ) {
            var next = workspace.grade
            next.audio.removed.toggle()
            workspace.edit(next.audio.removed ? "Remove Audio Track" : "Restore Audio Track", scope: .audio, grade: next)
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Open Audio…", symbol: "waveform") {
            workspace.openAudioTools()
        }
        return menu
    }
}

/// Isolates `workspace.playhead` observation to the ruler track.
private struct WorkspaceTrayRulerTrack: View {
    let workspace: Workspace
    let frameRate: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let height: CGFloat
    let beatGrid: [Double]?
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let canScrub: Bool
    @ObservedObject var state: NLETimelineViewState
    let interaction: NLETimelineActionHandler

    var body: some View {
        NLETimelineRuler(
            duration: workspace.duration,
            frameRate: frameRate,
            playheadTime: workspace.playhead,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            height: height,
            beatGrid: beatGrid,
            snapTargets: snapTargets,
            snappingEnabled: snappingEnabled,
            canScrub: canScrub,
            compact: true,
            state: state,
            onScrub: { time, phase in
                interaction.scrub(to: time, phase: phase)
            }
        )
    }
}

/// File-scope hover state for compact vertical-rail tray buttons (avoids `@State` under CLT).
@MainActor
private final class WorkspaceTrayRailHoverState: ObservableObject {
    @Published var isHovered = false
}

/// Compact Add Text button (`25 × 18 pt`) for the vertical LHS timeline rail when text overlays are present.
@MainActor
private struct WorkspaceTrayAddTextButton: View {
    let action: () -> Void
    @StateObject private var hover = WorkspaceTrayRailHoverState()

    init(action: @escaping () -> Void) {
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 25, height: 18)
                .background {
                    if hover.isHovered {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("Add Text")
        .optionTooltip("Add Text", detail: "Adds a title at the playhead without leaving this tab.")
    }
}

/// Isolates `workspace.playhead` observation for compact Moments leading icon in the vertical LHS rail.
@MainActor
private struct WorkspaceTrayMomentsLeading: View {
    @ObservedObject var workspace: Workspace
    let actions: MomentsLaneActions
    @StateObject private var hover = WorkspaceTrayRailHoverState()

    init(workspace: Workspace, actions: MomentsLaneActions) {
        self.workspace = workspace
        self.actions = actions
    }

    var body: some View {
        let canAdd = workspace.canAddMoment
            && actions.add != nil
            && workspace.duration > 0
            && workspace.playhead >= 0
            && workspace.playhead < workspace.duration

        Button {
            actions.add?(workspace.playhead)
        } label: {
            Image(systemName: "sparkles")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 25, height: 18)
                .background {
                    if hover.isHovered && canAdd {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canAdd)
        .opacity(canAdd ? 1 : 0.38)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("Add Moment at Playhead")
        .optionTooltip(
            "Add Moment at Playhead",
            detail: "Mark a moment from 2 seconds before to 3 seconds after the playhead, within the footage around it.",
            action: .addMoment
        )
    }
}

/// Isolates `workspace.playhead` observation for compact Moments `<` `>` navigation in the trailing column.
@MainActor
private struct WorkspaceTrayMomentsTrailing: View {
    @ObservedObject var workspace: Workspace
    let actions: MomentsLaneActions

    var body: some View {
        let entries = workspace.momentLaneEntries
        let previous = MomentsLaneNavigation.previous(before: workspace.playhead, in: entries)
        let next = MomentsLaneNavigation.next(after: workspace.playhead, in: entries)
        let count = entries.filter(\.isVisible).count
        let countText = count == 1 ? "1 moment" : "\(count) moments"

        HStack(spacing: 2) {
            Button {
                if let previous { activate(previous) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: 19, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(previous == nil)
            .opacity(previous == nil ? 0.35 : 1)
            .accessibilityLabel("Previous Moment")
            .optionTooltip(
                "Previous Moment (\(countText))",
                detail: "Select the previous moment and jump to its start.",
                action: .previousMoment
            )

            Button {
                if let next { activate(next) }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: 19, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(next == nil)
            .opacity(next == nil ? 0.35 : 1)
            .accessibilityLabel("Next Moment")
            .optionTooltip(
                "Next Moment (\(countText))",
                detail: "Select the next moment and jump to its start.",
                action: .nextMoment
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Moments navigation (\(countText))")
    }

    private func activate(_ entry: MomentsLaneEntry) {
        actions.select(entry.id)
        if let time = entry.navigationTime { actions.seek(time) }
    }
}

/// Isolates `workspace.playhead` observation for Moments track inside the synchronized `ScrollView`.
private struct WorkspaceTrayMomentsTrack: View {
    @ObservedObject var workspace: Workspace
    let actions: MomentsLaneActions
    let pixelsPerSecond: Double
    let width: CGFloat
    let rowHeight: CGFloat

    var body: some View {
        MomentsLaneTrack(
            entries: workspace.momentLaneEntries,
            selectedID: workspace.selectedMomentID,
            duration: workspace.duration,
            playhead: workspace.playhead,
            actions: actions,
            allowsAdd: workspace.canAddMoment,
            width: width,
            height: MomentsLaneLayout.trackHeight,
            showsPlayhead: false,
            pixelsPerSecond: pixelsPerSecond
        )
        .frame(width: width, height: rowHeight, alignment: .center)
    }
}

/// Isolates `workspace.playhead` observation to the continuous playhead & snap guide overlay.
private struct WorkspaceTrayPlayheadOverlay: View {
    let workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let frameRate: Double
    let height: CGFloat

    var body: some View {
        NLEPlayheadOverlay(
            playheadTime: workspace.playhead,
            duration: workspace.duration,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            height: height,
            snapGuide: nleState.activeSnapGuide
        )
        .onChange(of: workspace.playhead) { _, nextPlayhead in
            nleState.followPlayheadIfNeeded(
                playhead: nextPlayhead,
                duration: workspace.duration,
                viewportWidth: viewportWidth,
                frameRate: frameRate
            )
        }
    }
}
