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

    /// Width of the media selector's control column at its left edge.
    static let edgeColumnWidth: CGFloat = 30
    /// A cell in that column: one icon, short enough for its four to fit the strip.
    static let edgeCellSize = CGSize(width: edgeColumnWidth, height: 24)
    /// Space between the last control of a row and the column's right edge.
    static let rowTrailingInset: CGFloat = 6

    var body: some View {
        VStack(spacing: 0) {
            switch layout.transport {
            case .clip:
                // The row shows as much as the column has room for. A narrower column first shortens the transport
                // (the playhead time alone, and the speed as a menu); only the narrowest drops Enhance's label.
                ViewThatFits(in: .horizontal) {
                    transportRow(compactTransport: false, compactControls: false)
                    transportRow(compactTransport: true, compactControls: false)
                    transportRow(compactTransport: true, compactControls: true)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .frame(maxWidth: .infinity)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                // Hidden lanes leave the transport row alone; `PreviewLayout` gives the canvas their height.
                if layout.showsLanes {
                    WorkspaceTrayTimelineStack(
                        workspace: workspace,
                        layout: layout,
                        nleState: workspace.nleTimelineState
                    )
                    .frame(height: layout.lanesHeight, alignment: .top)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.timeline")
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
            // The strip, rows and grid take the height `PreviewLayout` gives them; a hidden selector takes none. The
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

    /// The clip's transport row: Play, scrub bar, time and speed, then Grab Frame and, on the tabs that show the
    /// preview, the preview's controls at the right end.
    private func transportRow(compactTransport: Bool, compactControls: Bool) -> some View {
        HStack(spacing: 4) {
            TransportView(workspace: workspace, compact: compactTransport)
                .devLabel("TransportView", row: 1)
            VideoFrameActions(workspace: workspace)
            if layout.controlsPlacement == .clipTransport {
                PreviewControls(workspace: workspace, compact: compactControls)
                    .devLabel("PreviewControls", row: 1)
            }
        }
        .padding(.trailing, Self.rowTrailingInset)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
    }
}

// MARK: - Single-Clip NLE Tray Timeline Stack

/// Synchronized 3-column single-clip NLE timeline mounted inside `WorkspaceTray` when `layout.showsLanes`.
///
/// Preserves exact Plan 56/57 `PreviewLayout.lanesHeight` (`98 pt` without moments, `122 pt` with moments)
/// while upgrading the center tracks into a single synchronized horizontal `ScrollView` with zoomable ruler,
/// filmstrip thumbnails, active-only effect badges, audio envelope, magnetic snapping, and one continuous
/// playhead across all rows.
@MainActor
private struct WorkspaceTrayTimelineStack: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout
    @ObservedObject var nleState: NLETimelineViewState

    @StateObject private var filmstripLoader = NLEFilmstripLoader()
    @StateObject private var pinchState = NLEPinchGestureState()

    private static let rulerHeight: CGFloat = 16
    private static let overlayHeight: CGFloat = 14

    var body: some View {
        let hasOverlays = !workspace.grade.textOverlays.isEmpty
        let showsMoments = layout.showsMomentsLane
        let rulerHeight = Self.rulerHeight
        let momentsHeight: CGFloat = showsMoments ? LuttyCore.PreviewLayout.momentLaneHeight : 0
        let overlaysHeight: CGFloat = hasOverlays ? Self.overlayHeight : 0
        let videoHeight: CGFloat = hasOverlays ? 38 : 42
        let audioHeight: CGFloat = hasOverlays ? 30 : 40
        let totalHeight = rulerHeight + momentsHeight + overlaysHeight + videoHeight + audioHeight

        let snapshot = workspace.nleTimelineSnapshot(playheadTime: 0)
        let interaction = workspace.makeNLETimelineInteraction()
        let snapTargets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: false)
        let trailingWidth = TimelineLaneLayout.trailingWidth(showingConformChip: workspace.isHighFPSConformEligible)
        let segments = workspace.timelineSegments
        let suggestions = workspace.visibleShotSuggestions

        let videoLane = snapshot.lane(for: .video)
        let videoItems: [NLEVideoItem] = videoLane?.items.compactMap { item in
            if case .video(let video) = item { return video }
            return nil
        } ?? []
        let videoJoins: [NLETransitionItem] = videoLane?.joins ?? []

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

        HStack(alignment: .top, spacing: 8) {
            // 1. Fixed leading controls column
            VStack(alignment: .leading, spacing: 0) {
                NLEZoomToolbarControls(
                    state: nleState,
                    duration: workspace.duration,
                    frameRate: snapshot.frameRate,
                    canZoom: snapshot.capabilities.canZoom,
                    canSnap: snapshot.capabilities.canSnap,
                    compact: true,
                    anchorTimeProvider: { workspace.playhead }
                )
                .frame(width: TimelineLaneLayout.leading, height: rulerHeight, alignment: .leading)

                if showsMoments {
                    WorkspaceTrayMomentsLeading(workspace: workspace, actions: momentActions)
                        .frame(width: TimelineLaneLayout.leading, height: momentsHeight, alignment: .leading)
                }

                if hasOverlays {
                    Button {
                        workspace.page = .text
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "textformat")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("Text")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(LuttyTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: TimelineLaneLayout.leading, height: overlaysHeight, alignment: .leading)
                    .accessibilityLabel("Text overlays")
                    .help("Open Text tab to edit overlays.")
                }

                TimelineEditorLeadingControls(workspace: workspace)
                    .frame(width: TimelineLaneLayout.leading, height: videoHeight, alignment: .leading)

                AudioTimelineLeadingControls(workspace: workspace, compact: hasOverlays)
                    .frame(width: TimelineLaneLayout.leading, height: audioHeight, alignment: .leading)
            }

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
                let hasVideoBadges = videoItems.contains { !$0.effects.isEmpty }
                let suggestionHeight = hasVideoBadges
                    ? max(8, videoHeight - NLETimelineLayout.compactBadgeStripHeight)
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
                                    compact: true,
                                    onSelectItem: { id in interaction.selectItem(id: id) }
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
                                compact: true,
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
                                    let scale = CGFloat(pps)
                                    if let suggestion = ShotSuggestionTicks.hit(CGFloat(laneX), in: suggestions, scale: scale) {
                                        workspace.selectShotSuggestion(suggestion)
                                    } else {
                                        let t = NLETimelineGeometry.time(forX: laneX, pixelsPerSecond: pps, duration: workspace.duration)
                                        if let segment = TimelineSegment.containing(t, in: segments) {
                                            workspace.selectTimelineSegment(segment)
                                        }
                                    }
                                },
                                onBodyDoubleClick: { laneX in
                                    let scale = CGFloat(pps)
                                    if let suggestion = ShotSuggestionTicks.hit(CGFloat(laneX), in: suggestions, scale: scale) {
                                        workspace.selectShotSuggestion(suggestion)
                                    } else {
                                        let t = NLETimelineGeometry.time(forX: laneX, pixelsPerSecond: pps, duration: workspace.duration)
                                        if let segment = TimelineSegment.containing(t, in: segments) {
                                            workspace.deleteTimelineSegment(segment.id)
                                        }
                                    }
                                },
                                onBodySecondaryClick: { laneX in
                                    let scale = CGFloat(pps)
                                    if let suggestion = ShotSuggestionTicks.hit(CGFloat(laneX), in: suggestions, scale: scale) {
                                        workspace.selectShotSuggestion(suggestion)
                                    } else {
                                        let t = NLETimelineGeometry.time(forX: laneX, pixelsPerSecond: pps, duration: workspace.duration)
                                        workspace.splitTimeline(at: t)
                                    }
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
                                                    bottomInset: hasVideoBadges ? NLETimelineLayout.compactBadgeStripHeight : 0,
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
                                compact: true,
                                canToggleBypass: snapshot.capabilities.canToggleEffectBypass,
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

            // 3. Fixed trailing controls column
            VStack(alignment: .trailing, spacing: 0) {
                WorkspaceTrayRulerReadout(workspace: workspace, nleState: nleState)
                    .frame(width: trailingWidth, height: rulerHeight, alignment: .trailing)

                if showsMoments {
                    WorkspaceTrayMomentsTrailing(workspace: workspace, actions: momentActions)
                        .frame(width: trailingWidth, height: momentsHeight, alignment: .trailing)
                }

                if hasOverlays {
                    let count = workspace.grade.textOverlays.count
                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: trailingWidth, height: overlaysHeight, alignment: .trailing)
                        .accessibilityLabel(count == 1 ? "1 text overlay" : "\(count) text overlays")
                }

                TimelineEditorTrailingControls(workspace: workspace, nleState: nleState)
                    .frame(width: trailingWidth, height: videoHeight, alignment: .trailing)

                AudioTimelineTrailingControls(workspace: workspace, compact: hasOverlays)
                    .frame(width: trailingWidth, height: audioHeight, alignment: .trailing)
            }
        }
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .onChange(of: workspace.selection) { _, _ in
            nleState.fitToView()
            nleState.activeSnapGuide = nil
            nleState.selectedTransitionID = nil
        }
        .onDisappear {
            filmstripLoader.cancelAll()
        }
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

/// Isolates `workspace.playhead` observation to the compact trailing timecode readout on the ruler row.
private struct WorkspaceTrayRulerReadout: View {
    let workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        let shownTime = nleState.hoveredTime ?? workspace.playhead
        Text(NLETimelineView.formatTimecode(shownTime))
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(nleState.hoveredTime != nil ? LuttyTheme.accent : LuttyTheme.secondary)
            .lineLimit(1)
            .accessibilityLabel("Timeline time")
            .accessibilityValue(NLETimelineView.formatTimecode(shownTime))
    }
}

/// Isolates `workspace.playhead` observation for Moments leading controls.
private struct WorkspaceTrayMomentsLeading: View {
    @ObservedObject var workspace: Workspace
    let actions: MomentsLaneActions

    var body: some View {
        MomentsLaneLeadingControls(
            duration: workspace.duration,
            playhead: workspace.playhead,
            actions: actions,
            addShortcut: .addMoment,
            allowsAdd: workspace.canAddMoment
        )
    }
}

/// Isolates `workspace.playhead` observation for Moments trailing controls.
private struct WorkspaceTrayMomentsTrailing: View {
    @ObservedObject var workspace: Workspace
    let actions: MomentsLaneActions

    var body: some View {
        MomentsLaneTrailingControls(
            entries: workspace.momentLaneEntries,
            playhead: workspace.playhead,
            actions: actions,
            previousShortcut: .previousMoment,
            nextShortcut: .nextMoment
        )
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
