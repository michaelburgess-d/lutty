import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

// MARK: - NLETimelinePalette

/// Semantic timeline plot colours for effect badges and overlay lanes (kept in `NLETimelineView.swift`
/// to stay within the `semantic_plot` allowlist in `Scripts/check_theme_literals.py`).
@MainActor
package enum NLETimelinePalette {
    package static func badgeColor(for category: NLEEffectBadge.Category) -> Color {
        switch category {
        case .style: Color(.sRGB, red: 0.56, green: 0.42, blue: 0.92)
        case .colour: Color(.sRGB, red: 0.88, green: 0.56, blue: 0.18)
        case .retouch: Color(.sRGB, red: 0.86, green: 0.36, blue: 0.56)
        case .mask: Color(.sRGB, red: 0.18, green: 0.68, blue: 0.78)
        case .depth: Color(.sRGB, red: 0.34, green: 0.52, blue: 0.90)
        case .framing: Color(.sRGB, red: 0.26, green: 0.68, blue: 0.44)
        case .stabilise: Color(.sRGB, red: 0.22, green: 0.70, blue: 0.62)
        case .retime: LuttyTheme.accent
        case .audio: Color(.sRGB, red: 0.24, green: 0.74, blue: 0.58)
        case .motion: Color(.sRGB, red: 0.82, green: 0.66, blue: 0.20)
        case .transition: Color(.sRGB, red: 0.54, green: 0.58, blue: 0.72)
        }
    }

    package static func overlayTint(for category: NLEOverlayItem.Category) -> Color {
        switch category {
        case .textOverlay: Color(.sRGB, red: 0.74, green: 0.44, blue: 0.88)
        case .chapterCard: Color(.sRGB, red: 0.46, green: 0.56, blue: 0.92)
        case .moment: LuttyTheme.accent
        case .beat: .mint
        case .focusKeyframe: .cyan
        case .fxSpan: LuttyTheme.warning
        case .motionKeyframe: LuttyTheme.accent
        }
    }
}

// MARK: - NLETimelineView

/// Tab-agnostic, reusable visual NLE timeline component shared across single-clip editing,
/// Unify (Stage 3), and Composite (Stage 4).
package struct NLETimelineView: View {
    package enum Mode: Equatable, Sendable {
        case standard
        case compact
    }

    package let snapshot: NLETimelineSnapshot
    package let state: NLETimelineViewState
    package let interaction: NLETimelineActionHandler
    package var mode: Mode = .standard

    @StateObject private var filmstripLoader = NLEFilmstripLoader()
    @StateObject private var pinchState = NLEPinchGestureState()

    private static let standardLabelWidth: CGFloat = 72
    private static let compactLabelWidth: CGFloat = 56
    private static let toolbarHeight: CGFloat = 28

    package var body: some View {
        let isCompact = mode == .compact
        let rulerHeight: CGFloat = isCompact ? 16 : 22
        let labelWidth = isCompact ? Self.compactLabelWidth : Self.standardLabelWidth
        let lanes = snapshot.visibleLanes
        let totalTracksHeight = rulerHeight + lanes.reduce(CGFloat(0)) { $0 + laneHeight(for: $1, compact: isCompact) }
        let snapTargets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: true)

        VStack(spacing: 0) {
            if !isCompact {
                toolbar
                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .top, spacing: 0) {
                leadingLaneLabels(
                    lanes: lanes,
                    labelWidth: labelWidth,
                    rulerHeight: rulerHeight,
                    isCompact: isCompact
                )

                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(width: 1, height: totalTracksHeight)
                    .accessibilityHidden(true)

                scrollableTracksViewport(
                    lanes: lanes,
                    rulerHeight: rulerHeight,
                    totalTracksHeight: totalTracksHeight,
                    snapTargets: snapTargets,
                    isCompact: isCompact
                )
            }
        }
        .background(LuttyTheme.rail)
        .onDisappear {
            filmstripLoader.cancelAll()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Visual timeline")
    }

    private func leadingLaneLabels(
        lanes: [NLELane],
        labelWidth: CGFloat,
        rulerHeight: CGFloat,
        isCompact: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Time")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(width: labelWidth, height: rulerHeight, alignment: .leading)

            ForEach(lanes) { lane in
                let h = laneHeight(for: lane, compact: isCompact)
                HStack(spacing: 4) {
                    Image(systemName: laneIcon(for: lane.kind))
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                    Text(lane.title)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 6)
                .frame(width: labelWidth, height: h, alignment: .leading)
                .overlay(alignment: .top) {
                    Rectangle().fill(LuttyTheme.divider.opacity(0.45)).frame(height: 1)
                }
            }
        }
        .background(LuttyTheme.rail)
    }

    private func scrollableTracksViewport(
        lanes: [NLELane],
        rulerHeight: CGFloat,
        totalTracksHeight: CGFloat,
        snapTargets: [NLESnapTarget],
        isCompact: Bool
    ) -> some View {
        GeometryReader { proxy in
            let viewportWidth = max(1, proxy.size.width)
            let pps = state.effectivePixelsPerSecond(
                duration: snapshot.totalDuration,
                viewportWidth: viewportWidth,
                frameRate: snapshot.frameRate
            )
            let contentWidth = state.contentWidth(
                duration: snapshot.totalDuration,
                viewportWidth: viewportWidth,
                frameRate: snapshot.frameRate
            )

            ScrollView(.horizontal, showsIndicators: !state.isFitted) {
                ZStack(alignment: .topLeading) {
                    NLEPendingScrollBridge(state: state)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                    VStack(spacing: 0) {
                        NLETimelineRuler(
                            duration: snapshot.totalDuration,
                            frameRate: snapshot.frameRate,
                            playheadTime: snapshot.playheadTime,
                            pixelsPerSecond: pps,
                            contentWidth: contentWidth,
                            viewportWidth: viewportWidth,
                            height: rulerHeight,
                            beatGrid: snapshot.beatGrid,
                            snapTargets: snapTargets,
                            snappingEnabled: state.snappingEnabled && snapshot.capabilities.canSnap,
                            canScrub: snapshot.capabilities.canScrub,
                            compact: isCompact,
                            state: state,
                            onScrub: { time, phase in
                                interaction.scrub(to: time, phase: phase)
                            }
                        )

                        ForEach(lanes) { lane in
                            let h = laneHeight(for: lane, compact: isCompact)
                            laneTrackView(
                                lane: lane,
                                height: h,
                                pps: pps,
                                contentWidth: contentWidth,
                                viewportWidth: viewportWidth,
                                snapTargets: snapTargets,
                                compact: isCompact
                            )
                        }
                    }

                    if snapshot.totalDuration > 0 {
                        NLEPlayheadOverlay(
                            playheadTime: snapshot.playheadTime,
                            duration: snapshot.totalDuration,
                            pixelsPerSecond: pps,
                            contentWidth: contentWidth,
                            height: totalTracksHeight,
                            snapGuide: state.activeSnapGuide
                        )
                    }
                }
                .frame(width: contentWidth, height: totalTracksHeight, alignment: .topLeading)
            }
            .gesture(pinchZoomGesture(viewportWidth: viewportWidth))
            .onAppear {
                if abs(state.lastViewportWidth - viewportWidth) > 0.5 {
                    state.lastViewportWidth = viewportWidth
                }
            }
            .onChange(of: viewportWidth) { _, nextWidth in
                if abs(state.lastViewportWidth - nextWidth) > 0.5 {
                    state.lastViewportWidth = nextWidth
                }
            }
            .onChange(of: snapshot.playheadTime) { _, nextTime in
                state.followPlayheadIfNeeded(
                    playhead: nextTime,
                    duration: snapshot.totalDuration,
                    viewportWidth: viewportWidth,
                    frameRate: snapshot.frameRate
                )
            }
        }
        .frame(height: totalTracksHeight)
    }

    private func pinchZoomGesture(viewportWidth: CGFloat) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                guard snapshot.capabilities.canZoom, snapshot.totalDuration > 0 else { return }
                if pinchState.basePPS == nil {
                    pinchState.basePPS = state.effectivePixelsPerSecond(
                        duration: snapshot.totalDuration,
                        viewportWidth: viewportWidth,
                        frameRate: snapshot.frameRate
                    )
                }
                if let base = pinchState.basePPS {
                    state.setZoom(
                        scaleFactor: Double(value),
                        basePPS: base,
                        duration: snapshot.totalDuration,
                        viewportWidth: viewportWidth,
                        frameRate: snapshot.frameRate,
                        anchorTime: state.hoveredTime ?? snapshot.playheadTime
                    )
                }
            }
            .onEnded { _ in
                pinchState.basePPS = nil
            }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            NLEZoomToolbarControls(
                state: state,
                duration: snapshot.totalDuration,
                frameRate: snapshot.frameRate,
                canZoom: snapshot.capabilities.canZoom,
                canSnap: snapshot.capabilities.canSnap,
                compact: false,
                anchorTimeProvider: { snapshot.playheadTime }
            )

            Spacer(minLength: 8)

            Text(Self.timecodeReadout(
                current: state.hoveredTime ?? snapshot.playheadTime,
                total: snapshot.totalDuration
            ))
            .font(LuttyTheme.captionFont.weight(.medium).monospaced())
            .monospacedDigit()
            .foregroundStyle(state.hoveredTime != nil ? LuttyTheme.accent : LuttyTheme.secondary)
            .accessibilityLabel("Timeline time")

            if !snapshot.activeEffectSummary.isEmpty {
                let count = snapshot.activeEffectSummary.count
                Text(count == 1 ? "1 effect" : "\(count) effects")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(LuttyTheme.raised, in: Capsule())
                    .accessibilityLabel(count == 1 ? "1 active effect" : "\(count) active effects")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.toolbarHeight)
        .background(LuttyTheme.rail)
    }

    @ViewBuilder
    private func laneTrackView(
        lane: NLELane,
        height: CGFloat,
        pps: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat,
        snapTargets: [NLESnapTarget],
        compact: Bool
    ) -> some View {
        switch lane.kind {
        case .video, .scenes:
            let videoItems: [NLEVideoItem] = lane.items.compactMap { item in
                if case .video(let video) = item { return video }
                return nil
            }
            NLEVideoLaneView(
                items: videoItems,
                joins: lane.joins,
                duration: snapshot.totalDuration,
                pixelsPerSecond: pps,
                contentWidth: contentWidth,
                viewportWidth: viewportWidth,
                height: height,
                capabilities: snapshot.capabilities,
                compact: compact,
                state: state,
                filmstripLoader: filmstripLoader,
                interaction: interaction
            )
        case .audio, .music:
            let audioItems: [NLEAudioItem] = lane.items.compactMap { item in
                if case .audio(let audio) = item { return audio }
                return nil
            }
            NLEAudioLaneView(
                items: audioItems,
                duration: snapshot.totalDuration,
                pixelsPerSecond: pps,
                contentWidth: contentWidth,
                viewportWidth: viewportWidth,
                height: height,
                snapTargets: snapTargets,
                snappingEnabled: state.snappingEnabled && snapshot.capabilities.canSnap,
                canScrub: snapshot.capabilities.canScrub,
                compact: compact,
                state: state,
                interaction: interaction
            )
        case .overlays, .moments, .keyframes:
            let overlayItems: [NLEOverlayItem] = lane.items.compactMap { item in
                if case .overlay(let overlay) = item { return overlay }
                return nil
            }
            NLEOverlayLaneView(
                items: overlayItems,
                duration: snapshot.totalDuration,
                pixelsPerSecond: pps,
                contentWidth: contentWidth,
                height: height,
                compact: compact,
                onSelectItem: { id in interaction.selectItem(id: id) }
            )
        }
    }

    private func laneHeight(for lane: NLELane, compact: Bool) -> CGFloat {
        switch lane.kind {
        case .moments:
            return compact ? 24 : 26
        case .overlays:
            return compact ? 14 : 22
        case .keyframes:
            return compact ? 14 : 18
        case .video, .scenes:
            return compact ? 42 : 58
        case .audio, .music:
            return compact ? 36 : 46
        }
    }

    private func laneIcon(for kind: NLELane.Kind) -> String {
        switch kind {
        case .moments: "sparkles"
        case .overlays: "textformat"
        case .keyframes: "diamond"
        case .video: "film"
        case .scenes: "rectangle.3.group"
        case .audio: "waveform"
        case .music: "music.note"
        }
    }

    package static func timecodeReadout(current: Double, total: Double) -> String {
        "\(formatTimecode(current)) / \(formatTimecode(total))"
    }

    /// The transport's format, `M:SS.t`, so a time reads the same in the timeline as beside Play.
    package static func formatTimecode(_ seconds: Double) -> String {
        LuttyTimeFormat.tenths(seconds, rounding: .down)
    }

    package static func formatDurationShort(_ seconds: Double) -> String {
        LuttyTimeFormat.compactDuration(seconds)
    }

    package init(
        snapshot: NLETimelineSnapshot,
        state: NLETimelineViewState,
        interaction: NLETimelineActionHandler,
        mode: Mode = .standard
    ) {
        self.snapshot = snapshot
        self.state = state
        self.interaction = interaction
        self.mode = mode
    }
}

// MARK: - NLEZoomToolbarControls

/// Compact zoom (`-`, `Fit`, optional static `"180%"` readout, `+`) and magnetic `Snapping` toggle controls
/// shared by `NLETimelineView`, `WorkspaceTray`, and `CompositeTimeline` (`UX-090`, `A1-13`).
///
/// When `verticalGrid` is `true`, renders a single calm 2-button zoom row (`−` / `+`) using `LuttyRailCell`
/// (`26 × 24` minimum targets) so LHS timeline rails stay spacious and self-evident. Fit and Snapping live
/// in the rail's `Edit ▾` menu and trailing `Timeline` menu.
package struct NLEZoomToolbarControls: View {
    package let state: NLETimelineViewState
    package let duration: Double
    package var frameRate: Double = 30.0
    package var canZoom: Bool = true
    package var canSnap: Bool = true
    package var compact: Bool = false
    package var verticalGrid: Bool = false
    package var anchorTimeProvider: (() -> Double)? = nil

    package var body: some View {
        let zoomEnabled = canZoom && duration > 0
        let canZoomIn = zoomEnabled && state.canZoomIn(
            duration: duration,
            viewportWidth: state.lastViewportWidth,
            frameRate: frameRate
        )
        let snapEnabled = canSnap && duration > 0
        let zoomPercent = state.zoomPercentageLabel(
            duration: duration,
            viewportWidth: state.lastViewportWidth,
            frameRate: frameRate
        )

        if verticalGrid {
            verticalGridBody(
                zoomEnabled: zoomEnabled,
                canZoomIn: canZoomIn
            )
        } else {
            horizontalBody(
                zoomEnabled: zoomEnabled,
                canZoomIn: canZoomIn,
                snapEnabled: snapEnabled,
                zoomPercent: zoomPercent
            )
        }
    }

    private func verticalGridBody(
        zoomEnabled: Bool,
        canZoomIn: Bool
    ) -> some View {
        HStack(spacing: 2) {
            LuttyRailCell(
                title: "Zoom Out Timeline",
                detail: "Show more of the timeline at once."
            ) {
                state.zoomOut(
                    duration: duration,
                    viewportWidth: state.lastViewportWidth,
                    frameRate: frameRate,
                    anchorTime: state.hoveredTime ?? anchorTimeProvider?()
                )
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(LuttyTheme.iconSmallFont)
            }
            .disabled(!zoomEnabled || state.isFitted)

            LuttyRailCell(
                title: "Zoom In Timeline",
                detail: "Magnify the timeline for frame-accurate inspection."
            ) {
                state.zoomIn(
                    duration: duration,
                    viewportWidth: state.lastViewportWidth,
                    frameRate: frameRate,
                    anchorTime: state.hoveredTime ?? anchorTimeProvider?()
                )
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(LuttyTheme.iconSmallFont)
            }
            .disabled(!canZoomIn)
        }
        .frame(width: 54, height: 24)
    }

    private func horizontalBody(
        zoomEnabled: Bool,
        canZoomIn: Bool,
        snapEnabled: Bool,
        zoomPercent: String?
    ) -> some View {
        let buttonHeight: CGFloat = compact ? 22 : 24
        let iconWidth: CGFloat = compact ? 22 : 24
        let cornerRadius: CGFloat = compact ? LuttyTheme.badgeCornerRadius : LuttyTheme.fieldCornerRadius

        return HStack(spacing: compact ? 3 : 4) {
            Button {
                state.zoomOut(
                    duration: duration,
                    viewportWidth: state.lastViewportWidth,
                    frameRate: frameRate,
                    anchorTime: state.hoveredTime ?? anchorTimeProvider?()
                )
            } label: {
                Image(systemName: "minus")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: iconWidth, height: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!zoomEnabled || state.isFitted)
            .opacity(zoomEnabled && !state.isFitted ? 1 : 0.42)
            .accessibilityLabel("Zoom Out Timeline")
            .optionTooltip("Zoom Out Timeline", detail: "Show more of the timeline at once.", action: .timelineZoomOut)

            Button {
                state.fitToView()
            } label: {
                Text("Fit")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(state.isFitted ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
                    .padding(.horizontal, compact ? 6 : 8)
                    .frame(minWidth: compact ? 30 : 36, minHeight: buttonHeight, maxHeight: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: state.isFitted, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!zoomEnabled)
            .opacity(zoomEnabled ? 1 : 0.42)
            .accessibilityLabel("Fit Timeline to View")
            .accessibilityValue(zoomPercent ?? "Fit")
            .optionTooltip("Fit Timeline", detail: "Fit the full edited timeline to the available width.",
                           action: .timelineFit)

            if let zoomPercent {
                Text(zoomPercent)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Timeline zoom \(zoomPercent)")
            }

            Button {
                state.zoomIn(
                    duration: duration,
                    viewportWidth: state.lastViewportWidth,
                    frameRate: frameRate,
                    anchorTime: state.hoveredTime ?? anchorTimeProvider?()
                )
            } label: {
                Image(systemName: "plus")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: iconWidth, height: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canZoomIn)
            .opacity(canZoomIn ? 1 : 0.42)
            .accessibilityLabel("Zoom In Timeline")
            .optionTooltip("Zoom In Timeline", detail: "Magnify the timeline for frame-accurate inspection.",
                           action: .timelineZoomIn)

            Button {
                state.toggleSnapping()
            } label: {
                Image(systemName: "arrow.right.and.line.vertical.and.arrow.left")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(state.snappingEnabled ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: iconWidth, height: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: state.snappingEnabled, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!snapEnabled)
            .opacity(snapEnabled ? 1 : 0.42)
            .accessibilityLabel("Magnetic Snapping")
            .accessibilityValue(state.snappingEnabled ? "On" : "Off")
            .optionTooltip(
                "Magnetic Snapping",
                detail: state.snappingEnabled
                    ? "Snaps the playhead and edits to cuts, moments, overlays and beats."
                    : "Magnetic snapping is off. Click to snap the playhead and edits to cuts, moments, overlays and beats.",
                action: .toggleSnapping
            )
        }
    }

    package init(
        state: NLETimelineViewState,
        duration: Double,
        frameRate: Double = 30.0,
        canZoom: Bool = true,
        canSnap: Bool = true,
        compact: Bool = false,
        verticalGrid: Bool = false,
        anchorTimeProvider: (() -> Double)? = nil
    ) {
        self.state = state
        self.duration = duration
        self.frameRate = frameRate
        self.canZoom = canZoom
        self.canSnap = canSnap
        self.compact = compact
        self.verticalGrid = verticalGrid
        self.anchorTimeProvider = anchorTimeProvider
    }
}
