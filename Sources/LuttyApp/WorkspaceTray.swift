import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline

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

    /// Shared leading rail geometry aligning Transport (Play), NLE Timeline tool rail, and Media Selector
    /// controls to one vertical axis (`x = 8...66`, center `37 pt`, content starting cleanly at `x = 72 pt`).
    static let sharedLeadingInset: CGFloat = TimelineLaneLayout.inset
    static let sharedLeadingColumnWidth: CGFloat = TimelineLaneLayout.leading
    static let sharedLeadingSpacing: CGFloat = TimelineLaneLayout.columnSpacing
    /// Width of the media selector's control column at its left edge.
    static let edgeColumnWidth: CGFloat = sharedLeadingColumnWidth
    /// A cell in that column: one icon centered inside the shared leading rail column.
    static let edgeCellSize = CGSize(width: 28, height: 24)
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
        let hasKeyframes: Bool
        let showsMoments: Bool
        let rulerHeight: CGFloat
        let momentsHeight: CGFloat
        let overlaysHeight: CGFloat
        let keyframesHeight: CGFloat
        let videoHeight: CGFloat
        let audioHeight: CGFloat

        var totalHeight: CGFloat {
            rulerHeight + momentsHeight + overlaysHeight + keyframesHeight + videoHeight + audioHeight
        }
    }

    static func timelineMetrics(
        for workspace: Workspace,
        windowHeight: CGFloat,
        showsMoments: Bool
    ) -> TimelineMetrics {
        let hasOverlays = !workspace.grade.textOverlays.isEmpty
        let hasKeyframes = !workspace.grade.videoFX.isEmpty
            || workspace.grade.clipMotion.hasKeyframes
            || !(workspace.depthTimelineCoverage?.keyframes.isEmpty ?? true)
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
        let keyframesHeight: CGFloat = hasKeyframes ? 24 : 0
        // UX-089: Video and Audio lane heights remain comfortable standard heights (Compact Timeline retired).
        let videoHeight: CGFloat = 58
        let audioHeight: CGFloat = 48
        return TimelineMetrics(
            isCompact: false,
            hasOverlays: hasOverlays,
            hasKeyframes: hasKeyframes,
            showsMoments: showsMoments,
            rulerHeight: rulerHeight,
            momentsHeight: momentsHeight,
            overlaysHeight: overlaysHeight,
            keyframesHeight: keyframesHeight,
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

    // Status-bar hints for the tray's regions. Each names the person's own keys, and leaves out a key they turned off.

    private static var timelineHint: String? {
        let keys = LuttySettings.shared.shortcuts
        return HoverHints.line(
            "Drag an end to trim",
            keys.bindings(for: .split).first.map { "\($0.display) splits" },
            keys.bindings(for: .playPause).first.map { "\($0.display) plays" }
        )
    }

    private static var mediaHint: String? {
        HoverHints.line("⌘-click selects more", "⇧-click selects a range")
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
            } else if workspace.showsMultiReasonRow {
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

    var body: some View { workspace.ignoringSliderTicks { rows } }

    @ViewBuilder private var rows: some View {
        let _ = BodyCounts.note("WorkspaceTray")
        let resolvedWindowHeight = windowHeight ?? (NSApp.mainWindow?.frame.height ?? 900)
        VStack(spacing: 0) {
            switch layout.transport {
            case .clip:
                // Clean view-only transport row (`UX-025`, `UX-026`, `UX-027`, `B-B2`):
                // Playback (`TransportView`) | View-only `PreviewControls`. File actions & External Display live in `StagePreviewTopStrip`.
                // With lanes showing, the ruler scrubs and the timeline's tools take the bar's place.
                Group {
                    if layout.showsLanes {
                        ViewThatFits(in: .horizontal) {
                            if TimelineTrimTip.applies(to: workspace) { toolsRow(.all, showsTip: true) }
                            toolsRow(.all)
                            toolsRow(.all, compactTransport: true)
                            toolsRow(.main, compactTransport: true)
                            toolsRow(.main, compactTransport: true, foldPreviewChrome: true)
                            toolsRow(.none, compactTransport: true, foldPreviewChrome: true)
                            toolsRow(.none, compactTransport: true, foldPreviewChrome: true, foldsViewTools: true)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            transportRow(compactTransport: false, foldPreviewChrome: false, minimumScrubWidth: TimelineControl.comfortableWidth)
                            transportRow(compactTransport: true, foldPreviewChrome: false, minimumScrubWidth: TimelineControl.comfortableWidth)
                            transportRow(compactTransport: true, foldPreviewChrome: true, minimumScrubWidth: TimelineControl.comfortableWidth)
                            transportRow(compactTransport: true, foldPreviewChrome: true, minimumScrubWidth: 44)
                        }
                    }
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
                    } else if workspace.showsMultiReasonRow {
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
                    .luttyHint("timeline") { TimelineTrimTip.applies(to: workspace) ? nil : Self.timelineHint }
                    .accessibilityIdentifier("lutty.tray.timeline")
                } else if workspace.isVideo && workspace.grade.timeline.hasEdits {
                    TimelineHiddenEditsTrace(workspace: workspace)
                        .frame(height: Self.hiddenEditsTraceHeight)
                }
            case .storyboard:
                UnifyTransportBar(
                    workspace: workspace,
                    unify: workspace.unify,
                    layout: layout
                )
                .accessibilityIdentifier("lutty.tray.transport")
                .devLabel("UnifyTransportBar", row: 1)
                if layout.showsLanes {
                    UnifyNLETimelineView(
                        workspace: workspace,
                        unify: workspace.unify,
                        availableWidth: columnWidth
                    )
                    .frame(height: layout.lanesHeight, alignment: .top)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.timeline")
                    .devLabel("UnifyNLETimelineView", row: 1)
                }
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
            // While Find Frames is active on a video, candidate thumbnails temporarily replace the media selector.
            if layout.showsSelector {
                if workspace.frameFinderOpen && workspace.isVideo {
                    FrameFinderCandidateTray(
                        workspace: workspace,
                        controller: workspace.frameFinder,
                        height: layout.filmstripHeight,
                        columnHeight: layout.columnHeight,
                        maximumGridHeight: layout.maximumGridHeight
                    )
                    .frame(height: layout.filmstripHeight)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .devLabel("FrameFinderCandidateTray", row: 1)
                } else if layout.usesMediaRow {
                    MediaRow(workspace: workspace)
                        .frame(height: layout.filmstripHeight)
                        .clipped()
                        .luttyHint("media") { Self.mediaHint }
                        .background(LuttyTheme.rail)
                        .accessibilityIdentifier("lutty.tray.mediaSelector")
                        .devLabel("MediaRow", row: 1)
                } else {
                    MediaSelector(workspace: workspace, height: layout.filmstripHeight, columnHeight: layout.columnHeight,
                                  maximumGridHeight: layout.maximumGridHeight)
                        .frame(height: layout.filmstripHeight)
                        .clipped()
                        .luttyHint("media") { Self.mediaHint }
                        .background(LuttyTheme.rail)
                        .accessibilityIdentifier("lutty.tray.mediaSelector")
                        .devLabel("MediaSelector", row: 1)
                }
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

    /// The transport row while the lanes show: Play and the time, the timeline's tools, then the preview's controls.
    private func toolsRow(
        _ labels: LuttyToolLabels,
        compactTransport: Bool = false,
        foldPreviewChrome: Bool = false,
        foldsViewTools: Bool = false,
        showsTip: Bool = false
    ) -> some View {
        HStack(spacing: 6) {
            TransportView(workspace: workspace, compact: compactTransport, lanesShown: true)
                .fixedSize(horizontal: true, vertical: false)
                .devLabel("TransportView", row: 1)
            ClipTimelineTools(
                workspace: workspace,
                nleState: workspace.nleTimelineState,
                foldsViewTools: foldsViewTools,
                showsTip: showsTip
            )
            .luttyToolLabels(labels)
            .devLabel("ClipTimelineTools", row: 1)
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
                .foregroundStyle(LuttyTheme.muted)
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
            LuttyDivider()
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
                Text(ShortcutAction.split.named("or split by hand"))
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
            .optionTooltip("Sensitivity", detail: "High finds more shot changes, Low finds fewer. The list changes at once.")
            .accessibilityLabel("Shot detection sensitivity")
        }
        .padding(.horizontal, TimelineLaneLayout.inset)
        .padding(.vertical, 4)
        .background(LuttyTheme.raised.opacity(0.65))
        .overlay(alignment: .top) {
            LuttyDivider()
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

    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var filmstripLoader = NLEFilmstripLoader()
    @StateObject private var pinchState = NLEPinchGestureState()
    @FocusState private var timelineFocused: Bool

    private struct TrackContext {
        let metrics: WorkspaceTray.TimelineMetrics
        let snapshot: NLETimelineSnapshot
        let interaction: NLETimelineActionHandler
        let snapTargets: [NLESnapTarget]
        let leadingWidth: CGFloat
        let trailingWidth: CGFloat
        let segments: [TimelineSegment]
        let suggestions: [VisibleShotSuggestion]
        let videoItems: [NLEVideoItem]
        let videoJoins: [NLETransitionItem]
        let freezeSilentSpans: [NLETimeRange]
        let audioItems: [NLEAudioItem]
        let overlayItems: [NLEOverlayItem]
        let keyframeItems: [NLEOverlayItem]
        let keyframesLaneTitle: String
        let momentActions: MomentsLaneActions
    }

    private func makeTrackContext() -> TrackContext {
        let metrics = WorkspaceTray.timelineMetrics(
            for: workspace,
            windowHeight: windowHeight,
            showsMoments: layout.showsMomentsLane
        )
        let hasCuts = workspace.timelineSegments.count > 1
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
        let keyframesLane = snapshot.lane(for: .keyframes)
        var keyframeItems: [NLEOverlayItem] = keyframesLane?.items.compactMap { item in
            if case .overlay(let overlay) = item { return overlay }
            return nil
        } ?? []
        if workspace.isVideo && !workspace.grade.videoFX.isEmpty {
            let totalDur = max(0, workspace.duration)
            for span in workspace.grade.videoFX where !span.intensityTrack.isEmpty {
                for kf in span.intensityTrack.keyframes {
                    let t = min(totalDur, max(0, kf.time))
                    let pct = Int((min(1, max(0, kf.value)) * 100).rounded())
                    keyframeItems.append(
                        NLEOverlayItem(
                            id: "vfxkf:\(span.id.uuidString):\(Int((t * 1000).rounded()))",
                            entityUUID: span.id,
                            title: "\(span.kind.displayName) Intensity",
                            detail: "\(pct)%",
                            timeRange: NLETimeRange(start: t, end: t),
                            anchorTime: t,
                            category: .motionKeyframe,
                            isSelected: workspace.selectedTimelineKeyframeID
                                == "vfxkf:\(span.id.uuidString):\(Int((t * 1000).rounded()))",
                            isEnabled: span.enabled
                        )
                    )
                }
            }
        }
        let keyframesLaneTitle = keyframesLane?.title ?? "Effects"
        let momentActions = MomentsLaneActions(
            select: workspace.selectMoment,
            seek: { workspace.scrub(to: $0, precise: true) },
            add: workspace.addMoment,
            setBounds: workspace.setMomentBounds,
            remove: workspace.removeMoment,
            dismiss: workspace.dismissMoment,
            keep: workspace.keepMoment,
            cutToMoment: workspace.cutToMoment
        )
        return TrackContext(
            metrics: metrics,
            snapshot: snapshot,
            interaction: interaction,
            snapTargets: snapTargets,
            leadingWidth: leadingWidth,
            trailingWidth: trailingWidth,
            segments: workspace.timelineSegments,
            suggestions: workspace.visibleShotSuggestions,
            videoItems: videoItems,
            videoJoins: videoJoins,
            freezeSilentSpans: freezeSilentSpans,
            audioItems: audioItems,
            overlayItems: overlayItems,
            keyframeItems: keyframeItems,
            keyframesLaneTitle: keyframesLaneTitle,
            momentActions: momentActions
        )
    }

    var body: some View {
        let _ = BodyCounts.note("WorkspaceTrayTimelineStack")
        // The shots' badges name their styles' strengths, so a slider tick can change the lanes.
        let _ = workspace.timelineBadgeRevision
        workspace.ignoringSliderTicks { lanes }
    }

    @ViewBuilder private var lanes: some View {
        let ctx = makeTrackContext()
        let totalHeight = ctx.metrics.totalHeight

        HStack(alignment: .top, spacing: TimelineLaneLayout.columnSpacing) {
            leadingTrackColumn(ctx: ctx)

            GeometryReader { proxy in
                timelineTracksCanvas(ctx: ctx, viewportWidth: max(1, proxy.size.width))
            }
            .frame(height: totalHeight)

            trailingTrackColumn(ctx: ctx)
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
            if !workspace.timelineSelection.isEmpty || nleState.selectedTransitionID != nil
                || workspace.selectedMomentID != nil {
                workspace.keepOnlyTimelineSelection(nil)
                nleState.selectedTransitionID = nil
                workspace.videoEditDrillTarget = .clip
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
            nleState.drag.cancel()
            nleState.selectedTransitionID = nil
            nleState.highlightedItemID = nil
        }
        .onChange(of: workspace.grade.timeline.hasEdits) { _, hasEdits in
            // The first cut or trim shows the tip has done its job.
            if hasEdits { settings.dismissTip(TimelineTrimTip.tipID) }
        }
        .onDisappear {
            nleState.drag.cancel()
            nleState.cutTool.hide()
            filmstripLoader.cancelAll()
        }
    }

    // 1. The rail names each lane and mutes the audio. The tools are in the transport row above (`ClipTimelineTools`).
    private func leadingTrackColumn(ctx: TrackContext) -> some View {
        VStack(alignment: .center, spacing: 0) {
            Color.clear.frame(height: ctx.metrics.rulerHeight).accessibilityHidden(true)
            if ctx.metrics.showsMoments { laneName("Moments", height: ctx.metrics.momentsHeight) }
            if ctx.metrics.hasOverlays { laneName("Titles", height: ctx.metrics.overlaysHeight) }
            if ctx.metrics.hasKeyframes { laneName(ctx.keyframesLaneTitle, height: ctx.metrics.keyframesHeight) }
            laneName("Video", height: ctx.metrics.videoHeight)
            AudioTimelineLeadingControls(workspace: workspace, compact: true)
                .frame(width: ctx.leadingWidth, height: ctx.metrics.audioHeight, alignment: .center)
        }
        .frame(width: ctx.leadingWidth, height: ctx.metrics.totalHeight, alignment: .top)
        .clipped()
    }

    /// The lanes speak their own names, so VoiceOver skips these.
    private func laneName(_ name: String, height: CGFloat) -> some View {
        Text(name)
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .center)
            .accessibilityHidden(true)
    }

    // 2. Center synchronized horizontal ScrollView with continuous playhead
    private func timelineTracksCanvas(ctx: TrackContext, viewportWidth: CGFloat) -> some View {
        let pps = nleState.effectivePixelsPerSecond(
            duration: workspace.duration,
            viewportWidth: viewportWidth,
            frameRate: ctx.snapshot.frameRate
        )
        let contentWidth = nleState.contentWidth(
            duration: workspace.duration,
            viewportWidth: viewportWidth,
            frameRate: ctx.snapshot.frameRate
        )
        return ScrollView(.horizontal, showsIndicators: !nleState.isFitted) {
            ZStack(alignment: .topLeading) {
                NLEPendingScrollBridge(state: nleState)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(spacing: 0) {
                    WorkspaceTrayRulerTrack(
                        workspace: workspace,
                        frameRate: ctx.snapshot.frameRate,
                        pixelsPerSecond: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth,
                        height: ctx.metrics.rulerHeight,
                        beatGrid: ctx.snapshot.beatGrid,
                        snapTargets: ctx.snapTargets,
                        snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
                        canScrub: ctx.snapshot.capabilities.canScrub,
                        state: nleState,
                        interaction: ctx.interaction
                    )
                    .tutorialTarget(.scrub)

                    if ctx.metrics.showsMoments {
                        WorkspaceTrayMomentsTrack(
                            workspace: workspace,
                            actions: ctx.momentActions,
                            pixelsPerSecond: pps,
                            width: contentWidth,
                            rowHeight: ctx.metrics.momentsHeight
                        )
                        .devLabel("MomentsLane")
                    }

                    if ctx.metrics.hasOverlays {
                        timelineOverlayLane(ctx: ctx, pps: pps, contentWidth: contentWidth)
                    }

                    if ctx.metrics.hasKeyframes {
                        timelineKeyframesLane(ctx: ctx, pps: pps, contentWidth: contentWidth)
                    }

                    timelineVideoLane(
                        ctx: ctx,
                        pps: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth
                    )

                    timelineAudioLane(
                        ctx: ctx,
                        pps: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth
                    )
                    .zIndex(1)
                }

                // Does nothing until the Split key is held.
                NLECutToolOverlay(
                    tool: nleState.cutTool,
                    state: nleState,
                    duration: workspace.duration,
                    pixelsPerSecond: pps,
                    snapTargets: ctx.snapTargets,
                    snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
                    onCut: { ctx.interaction.split(at: $0) }
                )
                .frame(width: contentWidth, height: ctx.metrics.videoHeight + ctx.metrics.audioHeight)
                .offset(y: ctx.metrics.totalHeight - ctx.metrics.videoHeight - ctx.metrics.audioHeight)

                WorkspaceTrayPlayheadOverlay(
                    workspace: workspace,
                    nleState: nleState,
                    pixelsPerSecond: pps,
                    contentWidth: contentWidth,
                    viewportWidth: viewportWidth,
                    frameRate: ctx.snapshot.frameRate,
                    height: ctx.metrics.totalHeight
                )
            }
            .frame(width: contentWidth, height: ctx.metrics.totalHeight, alignment: .topLeading)
        }
        .gesture(pinchZoomGesture(ctx: ctx, viewportWidth: viewportWidth))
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

    private func timelineOverlayLane(
        ctx: TrackContext,
        pps: Double,
        contentWidth: CGFloat
    ) -> some View {
        NLEOverlayLaneView(
            items: ctx.overlayItems,
            duration: workspace.duration,
            pixelsPerSecond: pps,
            contentWidth: contentWidth,
            height: ctx.metrics.overlaysHeight,
            compact: ctx.metrics.isCompact,
            snapTargets: ctx.snapTargets,
            snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
            nudgeSeconds: 1 / max(1, ctx.snapshot.frameRate),
            state: nleState,
            onSelectItem: { id in
                timelineFocused = true
                ctx.interaction.selectItem(id: id)
            },
            onMoveOverlay: { id, delta in
                ctx.interaction.moveOverlay(id: id, delta: delta)
            },
            onTrimOverlay: { id, edge, delta in
                ctx.interaction.trimOverlay(id: id, edge: edge, delta: delta)
            },
            itemNativeMenu: { overlay in
                textOverlayNativeMenu(for: overlay)
            }
        )
    }

    private func timelineKeyframesLane(
        ctx: TrackContext,
        pps: Double,
        contentWidth: CGFloat
    ) -> some View {
        NLEOverlayLaneView(
            items: ctx.keyframeItems,
            duration: workspace.duration,
            pixelsPerSecond: pps,
            contentWidth: contentWidth,
            height: ctx.metrics.keyframesHeight,
            compact: true,
            snapTargets: ctx.snapTargets,
            snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
            nudgeSeconds: 1 / max(1, ctx.snapshot.frameRate),
            state: nleState,
            onSelectItem: { id in
                timelineFocused = true
                ctx.interaction.selectItem(id: id)
            },
            onMoveOverlay: { id, delta in
                ctx.interaction.moveOverlay(id: id, delta: delta)
            },
            onTrimOverlay: { id, edge, delta in
                ctx.interaction.trimOverlay(id: id, edge: edge, delta: delta)
            },
            onMoveKeyframe: { item, targetTime in
                // Moved by keys, the keyframe has the focus and keeps it for the next press.
                if workspace.sliderGesture == nil { timelineFocused = true }
                workspace.moveTimelineKeyframe(item: item, to: targetTime)
            },
            itemNativeMenu: { item in
                keyframeLaneNativeMenu(for: item)
            }
        )
        .accessibilityLabel("\(ctx.keyframesLaneTitle) lane")
    }

    private func timelineVideoLane(
        ctx: TrackContext,
        pps: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat
    ) -> some View {
        let isCompact = ctx.metrics.isCompact
        let videoHeight = ctx.metrics.videoHeight
        let hasVideoBadges = ctx.videoItems.contains { !$0.shotOnlyEffects.isEmpty }
        let suggestionHeight = hasVideoBadges
            ? max(8, videoHeight - (isCompact ? NLETimelineLayout.compactBadgeStripHeight : NLETimelineLayout.standardBadgeStripHeight))
            : videoHeight

        return NLEVideoLaneView(
            items: ctx.videoItems,
            joins: ctx.videoJoins,
            duration: workspace.duration,
            pixelsPerSecond: pps,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            height: videoHeight,
            capabilities: ctx.snapshot.capabilities,
            compact: isCompact,
            singleClipDifferenceBadges: true,
            fileWideEffects: ctx.snapshot.fileWideEffects,
            snapTargets: ctx.snapTargets,
            snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
            nudgeSeconds: 1 / max(1, ctx.snapshot.frameRate),
            state: nleState,
            filmstripLoader: filmstripLoader,
            interaction: ctx.interaction,
            itemAccessibilityLabel: { item in
                if let uuid = item.segmentUUID,
                   let seg = ctx.segments.first(where: { $0.id == uuid }) {
                    return workspace.ignoringSliderTicks { seg.spokenLabel(in: workspace) }
                }
                return item.title
            },
            onBodySingleClick: { laneX in
                timelineFocused = true
                let scale = CGFloat(pps)
                if let suggestion = ShotSuggestionTicks.hit(CGFloat(laneX), in: ctx.suggestions, scale: scale) {
                    workspace.selectShotSuggestion(suggestion)
                } else {
                    let t = NLETimelineGeometry.time(forX: laneX, pixelsPerSecond: pps, duration: workspace.duration)
                    if let segment = TimelineSegment.containing(t, in: ctx.segments) {
                        // UX-082: click selects the shot, shows its controls and moves the playhead to the click point.
                        workspace.openShotControls(segment.id)
                        workspace.scrub(to: t, precise: true)
                    }
                }
            },
            onBodyDoubleClickItem: { item in
                timelineFocused = true
                if let uuid = item.segmentUUID,
                   let seg = ctx.segments.first(where: { $0.id == uuid }) {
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
                            frameRate: ctx.snapshot.frameRate
                        )
                    }
                }
            },
            itemNativeMenu: { item in
                if let uuid = item.segmentUUID,
                   let seg = ctx.segments.first(where: { $0.id == uuid }) {
                    return ShotContextMenuItems.nsMenu(workspace: workspace, segment: seg, at: nleState.pointerTime)
                }
                return EmptyTimelineLaneContextMenuItems.nsMenu(workspace: workspace, nleState: nleState, at: nleState.pointerTime)
            },
            emptyLaneNativeMenu: {
                EmptyTimelineLaneContextMenuItems.nsMenu(workspace: workspace, nleState: nleState, at: nleState.pointerTime)
            },
            coverageOverlay: {
                workspace.ignoringSliderTicks {
                    videoCoverageOverlay(
                        pps: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth,
                        videoHeight: videoHeight,
                        hasVideoBadges: hasVideoBadges,
                        isCompact: isCompact
                    )
                }
            },
            suggestedCutsOverlay: {
                if workspace.duration > 0, !ctx.suggestions.isEmpty {
                    ShotSuggestionTicks(
                        workspace: workspace,
                        suggestions: ctx.suggestions,
                        scale: CGFloat(pps),
                        height: suggestionHeight
                    )
                }
            }
        )
        .devLabel("TimelineEditor")
    }

    @ViewBuilder
    private func videoCoverageOverlay(
        pps: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        videoHeight: CGFloat,
        hasVideoBadges: Bool,
        isCompact: Bool
    ) -> some View {
        if workspace.duration > 0 {
            let scale = CGFloat(pps)
            // Read here, in the lane that already follows the scroll offset, so scrolling leaves the stack alone.
            let window = nleState.visibleXWindow(
                contentWidth: contentWidth,
                viewportWidth: viewportWidth,
                overscanPoints: 256
            )
            ZStack(alignment: .topLeading) {
                if let coverage = workspace.smartMaskTimelineCoverage {
                    SmartMaskTimelineCoverageBar(
                        coverage: coverage,
                        width: contentWidth,
                        scale: scale,
                        layerName: workspace.displayedStyleLayer(withID: coverage.layerID)?.name,
                        windowStartX: window.startX,
                        windowWidth: window.width,
                        onSeekTime: { editedTime, promptTrack in
                            workspace.seekToSmartMaskTime(editedTime, promptTrack: promptTrack)
                        },
                        onLostSpanClick: coverage.lostSpans.isEmpty ? nil : { editedTime in
                            workspace.showMaskProblem(layerID: coverage.layerID, at: editedTime)
                        }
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
            .task(id: workspace.maskGapsKey) { await workspace.findMaskGaps() }
        }
    }

    private func timelineAudioLane(
        ctx: TrackContext,
        pps: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat
    ) -> some View {
        NLEAudioLaneView(
            items: ctx.audioItems,
            duration: workspace.duration,
            pixelsPerSecond: pps,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            height: ctx.metrics.audioHeight,
            snapTargets: ctx.snapTargets,
            snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
            canScrub: ctx.snapshot.capabilities.canScrub,
            compact: ctx.metrics.isCompact,
            canToggleBypass: ctx.snapshot.capabilities.canToggleEffectBypass,
            silentSpans: ctx.freezeSilentSpans,
            transitionJoins: ctx.videoJoins,
            onSelectAudioSplit: { join in
                timelineFocused = true
                workspace.handleNLESelectAudioSplit(join: join)
            },
            showsSourceTag: true,
            laneNativeMenu: {
                audioLaneNativeMenu()
            },
            onReturnFocusToTimeline: {
                timelineFocused = true
            },
            state: nleState,
            interaction: ctx.interaction
        )
        .devLabel("AudioTimeline")
    }

    private func pinchZoomGesture(ctx: TrackContext, viewportWidth: CGFloat) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                guard ctx.snapshot.capabilities.canZoom, workspace.duration > 0 else { return }
                if pinchState.basePPS == nil {
                    pinchState.basePPS = nleState.effectivePixelsPerSecond(
                        duration: workspace.duration,
                        viewportWidth: viewportWidth,
                        frameRate: ctx.snapshot.frameRate
                    )
                }
                if let base = pinchState.basePPS {
                    nleState.setZoom(
                        scaleFactor: Double(value),
                        basePPS: base,
                        duration: workspace.duration,
                        viewportWidth: viewportWidth,
                        frameRate: ctx.snapshot.frameRate,
                        anchorTime: nleState.hoveredTime ?? workspace.playhead
                    )
                }
            }
            .onEnded { _ in
                pinchState.basePPS = nil
            }
    }

    // 3. Sleek vertical trailing controls column (~42 pt; Compact Timeline button retired)
    private func trailingTrackColumn(ctx: TrackContext) -> some View {
        VStack(alignment: .center, spacing: 0) {
            Color.clear
                .frame(width: ctx.trailingWidth, height: ctx.metrics.rulerHeight)
                .accessibilityHidden(true)

            if ctx.metrics.showsMoments {
                WorkspaceTrayMomentsTrailing(workspace: workspace, actions: ctx.momentActions)
                    .frame(width: ctx.trailingWidth, height: ctx.metrics.momentsHeight, alignment: .center)
            }

            if ctx.metrics.hasOverlays {
                let count = workspace.grade.textOverlays.count
                let titleText = count == 1 ? "1 title" : "\(count) titles"
                Text("\(count)")
                    .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: ctx.trailingWidth, height: ctx.metrics.overlaysHeight, alignment: .center)
                    .accessibilityLabel(titleText)
                    .optionTooltip("Titles", detail: "\(titleText) on this clip.")
            }

            if ctx.metrics.hasKeyframes {
                Color.clear
                    .frame(width: ctx.trailingWidth, height: ctx.metrics.keyframesHeight)
                    .accessibilityHidden(true)
            }

            Group {
                if workspace.isHighFPSConformEligible {
                    HighFPSConformChip(workspace: workspace)
                } else {
                    Color.clear.accessibilityHidden(true)
                }
            }
            .frame(width: ctx.trailingWidth, height: ctx.metrics.videoHeight, alignment: .center)

            Color.clear
                .frame(width: ctx.trailingWidth, height: ctx.metrics.audioHeight)
                .accessibilityHidden(true)
        }
        .frame(width: ctx.trailingWidth, alignment: .center)
        .clipped()
    }

    private func textOverlayNativeMenu(for overlay: NLEOverlayItem) -> NSMenu? {
        let raw = overlay.id.hasPrefix("overlay:") ? String(overlay.id.dropFirst("overlay:".count)) : overlay.id
        guard let uuid = UUID(uuidString: raw) else { return nil }
        return TextOverlayMenu(workspace: workspace, overlayID: uuid) {
            workspace.selectedTextOverlay = uuid
            workspace.page = .text
        }.nsMenu()
    }

    private func keyframeLaneNativeMenu(for item: NLEOverlayItem) -> NSMenu? {
        if item.category == .fxSpan {
            let raw = item.id.hasPrefix("vfx:") ? String(item.id.dropFirst("vfx:".count)) : item.id
            guard let uuid = UUID(uuidString: raw),
                  let span = workspace.grade.videoFX.first(where: { $0.id == uuid }) else { return nil }
            let menu = LuttyNativeMenu.menu(title: span.kind.displayName)
            LuttyNativeMenu.addItem(
                to: menu,
                title: span.enabled ? "Disable \(span.kind.displayName)" : "Enable \(span.kind.displayName)",
                symbol: span.enabled ? "eye.slash" : "eye"
            ) {
                var updated = span
                updated.enabled.toggle()
                workspace.updateVideoFXSpan(
                    updated,
                    label: updated.enabled ? "Enable \(span.kind.displayName)" : "Disable \(span.kind.displayName)"
                )
            }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Remove FX",
                symbol: "trash"
            ) {
                workspace.removeVideoFXSpan(id: uuid)
            }
            return menu
        }

        if item.category == .motionKeyframe {
            let menu = LuttyNativeMenu.menu(title: item.title)
            let currentEasing = workspace.timelineKeyframeEasing(for: item)
            let menuEasings: [KeyframeEasing] = [.smooth, .easeInOut, .linear, .hold]
            LuttyNativeMenu.addSubmenu(
                to: menu,
                title: "Easing",
                symbol: "point.topleft.down.to.point.bottomright.curvepath"
            ) { submenu in
                for easing in menuEasings {
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: easing.displayName,
                        checked: currentEasing == easing
                    ) {
                        workspace.setTimelineKeyframeEasing(item: item, easing: easing)
                    }
                }
            }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Delete Keyframe",
                symbol: "trash"
            ) {
                workspace.deleteTimelineKeyframe(id: item.id)
            }
            return menu
        }

        return nil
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

/// Isolates `workspace.playhead` observation for compact Moments `<` `>` navigation in the trailing column.
@MainActor
private struct WorkspaceTrayMomentsTrailing: View {
    @ObservedObject var workspace: Workspace
    let actions: MomentsLaneActions

    var body: some View {
        // Built here, outside the scope, because it resolves every moment and does not depend on the playhead.
        let entries = workspace.momentLaneEntries
        PlayheadScope { navigation(entries) }
    }

    @ViewBuilder private func navigation(_ entries: [MomentsLaneEntry]) -> some View {
        let previous = MomentsLaneNavigation.previous(before: workspace.playhead, in: entries)
        let next = MomentsLaneNavigation.next(after: workspace.playhead, in: entries)
        let count = entries.filter(\.isVisible).count
        let countText = count == 1 ? "1 moment" : "\(count) moments"

        HStack(spacing: 2) {
            Button {
                if let previous { activate(previous) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(previous == nil)
            .opacity(previous == nil ? LuttyTheme.disabledOpacity : 1)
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
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(next == nil)
            .opacity(next == nil ? LuttyTheme.disabledOpacity : 1)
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
        let entries = workspace.momentLaneEntries
        PlayheadScope {
            MomentsLaneTrack(
                entries: entries,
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
        }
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
