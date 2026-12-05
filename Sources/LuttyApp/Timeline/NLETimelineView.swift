import AppKit
import LuttyCore
import SwiftUI

// MARK: - NLETimelineView

/// Tab-agnostic, reusable visual NLE timeline component shared across single-clip editing,
/// Unify (Stage 3), and Composite (Stage 4).
struct NLETimelineView: View {
    enum Mode: Equatable, Sendable {
        case standard
        case compact
    }

    let snapshot: NLETimelineSnapshot
    @ObservedObject var state: NLETimelineViewState
    let interaction: NLETimelineActionHandler
    var mode: Mode = .standard

    @StateObject private var filmstripLoader = NLEFilmstripLoader()
    @StateObject private var pinchState = NLEPinchGestureState()

    private static let standardLabelWidth: CGFloat = 72
    private static let compactLabelWidth: CGFloat = 56
    private static let toolbarHeight: CGFloat = 28

    var body: some View {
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
                // Fixed leading lane titles
                VStack(alignment: .leading, spacing: 0) {
                    Text("Time")
                        .font(.system(size: isCompact ? 9 : 10, weight: .medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(width: labelWidth, height: rulerHeight, alignment: .leading)

                    ForEach(lanes) { lane in
                        let h = laneHeight(for: lane, compact: isCompact)
                        HStack(spacing: 4) {
                            Image(systemName: laneIcon(for: lane.kind))
                                .font(.system(size: isCompact ? 9 : 10, weight: .medium))
                                .foregroundStyle(LuttyTheme.secondary)
                            Text(lane.title)
                                .font(.system(size: isCompact ? 9.5 : 10.5, weight: .medium))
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

                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(width: 1, height: totalTracksHeight)
                    .accessibilityHidden(true)

                // Synchronized horizontal scroll track stack
                GeometryReader { proxy in
                    let viewportWidth = max(1, proxy.size.width)
                    let pps = state.effectivePixelsPerSecond(duration: snapshot.totalDuration, viewportWidth: viewportWidth)
                    let contentWidth = state.contentWidth(duration: snapshot.totalDuration, viewportWidth: viewportWidth)

                    ScrollView(.horizontal, showsIndicators: !state.isFitted) {
                        ZStack(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                NLETimelineRuler(
                                    duration: snapshot.totalDuration,
                                    frameRate: snapshot.frameRate,
                                    playheadTime: snapshot.playheadTime,
                                    pixelsPerSecond: pps,
                                    contentWidth: contentWidth,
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
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                guard snapshot.capabilities.canZoom, snapshot.totalDuration > 0 else { return }
                                if pinchState.basePPS == nil {
                                    pinchState.basePPS = state.effectivePixelsPerSecond(
                                        duration: snapshot.totalDuration,
                                        viewportWidth: viewportWidth
                                    )
                                }
                                if let base = pinchState.basePPS {
                                    state.setZoom(
                                        scaleFactor: Double(value),
                                        basePPS: base,
                                        duration: snapshot.totalDuration,
                                        viewportWidth: viewportWidth
                                    )
                                }
                            }
                            .onEnded { _ in
                                pinchState.basePPS = nil
                            }
                    )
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
                }
                .frame(height: totalTracksHeight)
            }
        }
        .background(LuttyTheme.rail)
        .onDisappear {
            filmstripLoader.cancelAll()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Visual timeline")
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            NLEZoomToolbarControls(
                state: state,
                duration: snapshot.totalDuration,
                canZoom: snapshot.capabilities.canZoom,
                canSnap: snapshot.capabilities.canSnap,
                compact: false
            )

            Spacer(minLength: 8)

            Text(Self.timecodeReadout(
                current: state.hoveredTime ?? snapshot.playheadTime,
                total: snapshot.totalDuration
            ))
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(state.hoveredTime != nil ? LuttyTheme.accent : LuttyTheme.secondary)
            .accessibilityLabel("Timeline time")

            if !snapshot.activeEffectSummary.isEmpty {
                let count = snapshot.activeEffectSummary.count
                Text(count == 1 ? "1 effect" : "\(count) effects")
                    .font(.system(size: 10.5, weight: .medium))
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

    static func timecodeReadout(current: Double, total: Double) -> String {
        "\(formatTimecode(current)) / \(formatTimecode(total))"
    }

    static func formatTimecode(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        let totalCentiseconds = Int((safe * 100.0).rounded())
        let centiseconds = totalCentiseconds % 100
        let totalSeconds = totalCentiseconds / 100
        let minutes = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d.%02d", locale: Locale(identifier: "en_US_POSIX"), minutes, secs, centiseconds)
    }

    static func formatDurationShort(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        let posix = Locale(identifier: "en_US_POSIX")
        if safe >= 60 {
            let mins = Int(safe) / 60
            let secs = Int(safe) % 60
            return String(format: "%d:%02d", locale: posix, mins, secs)
        }
        if safe >= 10 {
            return String(format: "%.1fs", locale: posix, safe)
        }
        return String(format: "%.2fs", locale: posix, safe)
    }
}

// MARK: - NLEZoomToolbarControls

/// Compact zoom (`-`, `Fit`/`1.5×`, `+`) and magnetic `Snapping` toggle controls shared by
/// `NLETimelineView` and `WorkspaceTray`.
struct NLEZoomToolbarControls: View {
    @ObservedObject var state: NLETimelineViewState
    let duration: Double
    var canZoom: Bool = true
    var canSnap: Bool = true
    var compact: Bool = false

    var body: some View {
        let zoomEnabled = canZoom && duration > 0
        let snapEnabled = canSnap && duration > 0
        let buttonHeight: CGFloat = compact ? 15 : 22
        let iconWidth: CGFloat = compact ? 16 : 22
        let labelFont: Font = compact
            ? .system(size: 9, weight: .semibold, design: .monospaced)
            : .system(size: 10.5, weight: .semibold, design: .monospaced)
        let iconFont: Font = compact
            ? .system(size: 8.5, weight: .semibold)
            : .system(size: 10, weight: .semibold)
        let cornerRadius: CGFloat = compact ? 4 : 5

        HStack(spacing: compact ? 2 : 4) {
            Button {
                state.zoomOut(duration: duration, viewportWidth: state.lastViewportWidth)
            } label: {
                Image(systemName: "minus")
                    .font(iconFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: iconWidth, height: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!zoomEnabled || state.isFitted)
            .opacity(zoomEnabled && !state.isFitted ? 1 : 0.42)
            .accessibilityLabel("Zoom Out Timeline")
            .optionTooltip("Zoom Out Timeline", detail: "Show more of the timeline at once.")

            Button {
                state.fitToView()
            } label: {
                Text(state.zoomLabel(duration: duration, viewportWidth: state.lastViewportWidth))
                    .font(labelFont)
                    .monospacedDigit()
                    .foregroundStyle(state.isFitted ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
                    .padding(.horizontal, compact ? 4 : 6)
                    .frame(minWidth: compact ? 26 : 36, minHeight: buttonHeight, maxHeight: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: state.isFitted, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!zoomEnabled)
            .opacity(zoomEnabled ? 1 : 0.42)
            .accessibilityLabel("Fit Timeline to View")
            .accessibilityValue(state.zoomLabel(duration: duration, viewportWidth: state.lastViewportWidth))
            .optionTooltip("Fit Timeline", detail: "Fit the full edited timeline to the available width.")

            Button {
                state.zoomIn(duration: duration, viewportWidth: state.lastViewportWidth)
            } label: {
                Image(systemName: "plus")
                    .font(iconFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(width: iconWidth, height: buttonHeight)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: cornerRadius) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!zoomEnabled)
            .opacity(zoomEnabled ? 1 : 0.42)
            .accessibilityLabel("Zoom In Timeline")
            .optionTooltip("Zoom In Timeline", detail: "Magnify the timeline for frame-accurate inspection.")

            Button {
                state.toggleSnapping()
            } label: {
                Image(systemName: "magnet")
                    .font(iconFont)
                    .foregroundStyle(state.snappingEnabled ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: compact ? 18 : 24, height: buttonHeight)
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
                    ? "Snaps scrubbing to cuts, moments, overlays, and beats. Click to turn off."
                    : "Magnetic snapping is off. Click to turn on."
            )
        }
    }
}

// MARK: - NLETimelineRuler

/// Adaptive Retina pixel-aligned time ruler with optional beat grid ticks, hover indicator,
/// playhead cap, and precision magnetic-snap scrubbing.
struct NLETimelineRuler: View {
    let duration: Double
    let frameRate: Double
    let playheadTime: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    let beatGrid: [Double]?
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let canScrub: Bool
    var compact: Bool = false
    @ObservedObject var state: NLETimelineViewState
    let onScrub: (Double, NLEScrubPhase) -> Void

    @Environment(\.displayScale) private var displayScale
    @StateObject private var scrubState = NLEScrubGestureState()

    var body: some View {
        let scale = Double(max(1, displayScale))
        Canvas { context, size in
            // Subtle ruler background & bottom hairline
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.20)))
            let bottomLine = Path { path in
                let y = size.height - 0.5
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(bottomLine, with: .color(LuttyTheme.divider.opacity(0.75)), lineWidth: 1)

            guard duration > 0, pixelsPerSecond > 0 else { return }

            let ticks = NLETimelineGeometry.rulerTicks(
                duration: duration,
                frameRate: frameRate,
                pixelsPerSecond: pixelsPerSecond
            )

            let majorTickHeight: CGFloat = compact ? 6 : 8
            let minorTickHeight: CGFloat = compact ? 3 : 4
            let labelFontSize: CGFloat = compact ? 8.5 : 9.5

            for tick in ticks {
                let tx = CGFloat(NLETimelineGeometry.x(forTime: tick.time, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                guard tx >= -1, tx <= size.width + 1 else { continue }
                let tickH = tick.isMajor ? majorTickHeight : minorTickHeight
                var line = Path()
                line.move(to: CGPoint(x: tx, y: size.height - tickH))
                line.addLine(to: CGPoint(x: tx, y: size.height))
                context.stroke(
                    line,
                    with: .color(tick.isMajor ? LuttyTheme.secondary.opacity(0.75) : LuttyTheme.secondary.opacity(0.32)),
                    lineWidth: 1
                )
                if tick.isMajor, let label = tick.label, tx < size.width - 28 {
                    let text = Text(label)
                        .font(.system(size: labelFontSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(LuttyTheme.secondary.opacity(0.9))
                    context.draw(
                        text,
                        at: CGPoint(x: tx + 3, y: compact ? 1 : 2),
                        anchor: .topLeading
                    )
                }
            }

            // Optional beat grid ticks
            if let beats = beatGrid, !beats.isEmpty {
                for beat in beats where beat >= 0 && beat <= duration {
                    let bx = CGFloat(NLETimelineGeometry.x(forTime: beat, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                    guard bx >= 0, bx <= size.width else { continue }
                    var beatLine = Path()
                    beatLine.move(to: CGPoint(x: bx, y: size.height - (compact ? 4 : 6)))
                    beatLine.addLine(to: CGPoint(x: bx, y: size.height))
                    context.stroke(beatLine, with: .color(Color.mint.opacity(0.7)), lineWidth: 1.25)
                }
            }

            // Hover indicator
            if let hovered = state.hoveredTime, hovered >= 0, hovered <= duration {
                let hx = CGFloat(NLETimelineGeometry.x(forTime: hovered, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                var hoverLine = Path()
                hoverLine.move(to: CGPoint(x: hx, y: 0))
                hoverLine.addLine(to: CGPoint(x: hx, y: size.height))
                context.stroke(hoverLine, with: .color(LuttyTheme.accent.opacity(0.75)), lineWidth: 1)
            }

            // Playhead cap triangle
            let px = min(
                max(0, size.width - 1),
                CGFloat(NLETimelineGeometry.x(forTime: playheadTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
            )
            let capHalf: CGFloat = compact ? 3.5 : 4.5
            let capHeight: CGFloat = compact ? 5 : 6.5
            var cap = Path()
            cap.move(to: CGPoint(x: px - capHalf, y: size.height - capHeight))
            cap.addLine(to: CGPoint(x: px + capHalf, y: size.height - capHeight))
            cap.addLine(to: CGPoint(x: px, y: size.height))
            cap.closeSubpath()
            context.fill(cap, with: .color(.white))
        }
        .frame(width: contentWidth, height: height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard duration > 0, pixelsPerSecond > 0 else {
                if state.hoveredTime != nil { state.hoveredTime = nil }
                return
            }
            switch phase {
            case .active(let location):
                state.hoveredTime = NLETimelineGeometry.time(
                    forX: Double(location.x),
                    pixelsPerSecond: pixelsPerSecond,
                    duration: duration
                )
            case .ended:
                state.hoveredTime = nil
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard canScrub, duration > 0, pixelsPerSecond > 0 else { return }
                    let rawTime = NLETimelineGeometry.time(
                        forX: Double(value.location.x),
                        pixelsPerSecond: pixelsPerSecond,
                        duration: duration
                    )
                    let snap = NLETimelineGeometry.snap(
                        time: rawTime,
                        targets: snapTargets,
                        pixelsPerSecond: pixelsPerSecond,
                        enabled: snappingEnabled,
                        excludingKinds: [.playhead]
                    )
                    state.activeSnapGuide = snap
                    let resolvedTime = snap?.snappedTime ?? rawTime
                    if !scrubState.isScrubbing {
                        scrubState.isScrubbing = true
                        onScrub(resolvedTime, .began)
                    } else {
                        onScrub(resolvedTime, .changed)
                    }
                }
                .onEnded { value in
                    guard canScrub, duration > 0, pixelsPerSecond > 0 else { return }
                    let rawTime = NLETimelineGeometry.time(
                        forX: Double(value.location.x),
                        pixelsPerSecond: pixelsPerSecond,
                        duration: duration
                    )
                    let snap = NLETimelineGeometry.snap(
                        time: rawTime,
                        targets: snapTargets,
                        pixelsPerSecond: pixelsPerSecond,
                        enabled: snappingEnabled,
                        excludingKinds: [.playhead]
                    )
                    let resolvedTime = snap?.snappedTime ?? rawTime
                    scrubState.isScrubbing = false
                    state.activeSnapGuide = nil
                    onScrub(resolvedTime, .ended)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline ruler")
        .accessibilityValue(NLETimelineView.formatTimecode(playheadTime))
        .help("Click or drag along the ruler to scrub.")
    }
}

// MARK: - NLEVideoLaneView

/// Proportional video/segment lane with tiled async filmstrip thumbnails, speed ramp sparklines,
/// per-shot override pip, optional coverage/suggested-cut slots, hover trim handles,
/// transition join bowties, and bottom `NLEEffectBadgeStrip`.
struct NLEVideoLaneView<CoverageOverlay: View, SuggestedCutsOverlay: View>: View {
    let items: [NLEVideoItem]
    let joins: [NLETransitionItem]
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    let capabilities: NLETimelineCapabilities
    var compact: Bool = false
    @ObservedObject var state: NLETimelineViewState
    @ObservedObject var filmstripLoader: NLEFilmstripLoader
    let interaction: NLETimelineActionHandler
    var itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil
    var onBodySingleClick: ((Double) -> Void)? = nil
    var onBodyDoubleClick: ((Double) -> Void)? = nil
    var onBodySecondaryClick: ((Double) -> Void)? = nil
    @ViewBuilder var coverageOverlay: () -> CoverageOverlay
    @ViewBuilder var suggestedCutsOverlay: () -> SuggestedCutsOverlay

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    init(
        items: [NLEVideoItem],
        joins: [NLETransitionItem],
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        height: CGFloat,
        capabilities: NLETimelineCapabilities,
        compact: Bool = false,
        state: NLETimelineViewState,
        filmstripLoader: NLEFilmstripLoader,
        interaction: NLETimelineActionHandler,
        itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil,
        onBodySingleClick: ((Double) -> Void)? = nil,
        onBodyDoubleClick: ((Double) -> Void)? = nil,
        onBodySecondaryClick: ((Double) -> Void)? = nil,
        @ViewBuilder coverageOverlay: @escaping () -> CoverageOverlay,
        @ViewBuilder suggestedCutsOverlay: @escaping () -> SuggestedCutsOverlay
    ) {
        self.items = items
        self.joins = joins
        self.duration = duration
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.height = height
        self.capabilities = capabilities
        self.compact = compact
        self.state = state
        self.filmstripLoader = filmstripLoader
        self.interaction = interaction
        self.itemAccessibilityLabel = itemAccessibilityLabel
        self.onBodySingleClick = onBodySingleClick
        self.onBodyDoubleClick = onBodyDoubleClick
        self.onBodySecondaryClick = onBodySecondaryClick
        self.coverageOverlay = coverageOverlay
        self.suggestedCutsOverlay = suggestedCutsOverlay
    }

    private var badgeStripHeight: CGFloat { compact ? 14 : 18 }
    private var tileWidth: CGFloat { max(24, min(64, height * 1.45)) }

    var body: some View {
        let scale = Double(max(1, displayScale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let requests = computeTileRequests()
        let requestSig = tileSignature(for: requests)

        ZStack(alignment: .topLeading) {
            // 1. Base lane background
            RoundedRectangle(cornerRadius: 3)
                .fill(.black.opacity(0.24))
                .frame(width: contentWidth, height: height)

            // 2. Proportional video items (visuals + upper-body EditorClicks, badges strictly above)
            ForEach(items) { item in
                let rect = NLETimelineGeometry.rect(
                    for: item.timeRange,
                    pixelsPerSecond: pixelsPerSecond,
                    height: Double(height),
                    displayScale: scale
                )
                let itemWidth = max(2, rect.width)
                let showBadges = !item.effects.isEmpty && itemWidth >= 22
                let effectiveBadgeHeight: CGFloat = showBadges ? badgeStripHeight : 0
                let upperBodyHeight = max(8, height - effectiveBadgeHeight)
                let a11yLabel = itemAccessibilityLabel?(item) ?? defaultAccessibilityLabel(for: item)

                ZStack(alignment: .topLeading) {
                    // Decorative visual body (never swallows clicks)
                    videoItemBody(item: item, width: itemWidth, emphasise: emphasise)
                        .allowsHitTesting(false)

                    // Upper-body interactive gesture region (strictly above/outside bottom badge strip!)
                    itemBodyGestureSurface(
                        item: item,
                        itemStartX: rect.minX,
                        width: itemWidth,
                        bodyHeight: upperBodyHeight,
                        accessibilityLabel: a11yLabel
                    )

                    // Trim handles (when trimming is supported and bar is wide enough)
                    if capabilities.canTrim,
                       Double(itemWidth) >= NLETimelineGeometry.defaultMinimumTrimItemWidth,
                       item.kind != .gap {
                        NLETrimHandleView(
                            itemID: item.id,
                            edge: .leading,
                            height: upperBodyHeight,
                            pixelsPerSecond: pixelsPerSecond,
                            onCommitDelta: { delta in
                                interaction.trimEdge(id: item.id, edge: .leading, delta: delta)
                            }
                        )
                        NLETrimHandleView(
                            itemID: item.id,
                            edge: .trailing,
                            height: upperBodyHeight,
                            pixelsPerSecond: pixelsPerSecond,
                            onCommitDelta: { delta in
                                interaction.trimEdge(id: item.id, edge: .trailing, delta: delta)
                            }
                        )
                        .offset(x: max(0, itemWidth - 8))
                    }

                    // Bottom effect badge strip — layered strictly ABOVE EditorClicks!
                    if showBadges {
                        NLEEffectBadgeStrip(
                            badges: item.effects,
                            availableWidth: max(0, itemWidth - 4),
                            compact: compact,
                            canToggleBypass: capabilities.canToggleEffectBypass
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
                }
                .frame(width: itemWidth, height: height, alignment: .topLeading)
                .offset(x: rect.minX)
            }

            // 3. Optional coverage / keyframe overlay slot (top 4 pt bar, non-interactive)
            coverageOverlay()
                .allowsHitTesting(false)

            // 4. Optional suggested cuts slot
            suggestedCutsOverlay()

            // 5. Transition join bowties/bridges layered strictly ABOVE segment body gestures
            ForEach(joins) { join in
                NLETransitionJoinView(
                    join: join,
                    pixelsPerSecond: pixelsPerSecond,
                    laneHeight: height,
                    compact: compact,
                    canEdit: join.isEditable && capabilities.canEditTransitions,
                    isSelected: join.isSelected || state.selectedTransitionID == join.id,
                    onSelect: {
                        state.selectedTransitionID = join.id
                        interaction.selectTransition(id: join.id)
                    },
                    onResize: { newDuration in
                        interaction.resizeTransition(id: join.id, duration: newDuration)
                    }
                )
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .onAppear {
            filmstripLoader.updateVisibleTiles(requests, sourceSignature: sourceSignature)
        }
        .onChange(of: requestSig) { _, _ in
            filmstripLoader.updateVisibleTiles(requests, sourceSignature: sourceSignature)
        }
    }

    @ViewBuilder
    private func itemBodyGestureSurface(
        item: NLEVideoItem,
        itemStartX: CGFloat,
        width: CGFloat,
        bodyHeight: CGFloat,
        accessibilityLabel: String
    ) -> some View {
        let singleHandler: (EditorClicks.Click) -> Void = { click in
            let laneX = Double(itemStartX + click.point.x)
            if let onBodySingleClick {
                onBodySingleClick(laneX)
            } else {
                interaction.selectItem(id: item.id)
            }
        }
        let doubleHandler: ((EditorClicks.Click) -> Void)? = if let onBodyDoubleClick {
            { click in onBodyDoubleClick(Double(itemStartX + click.point.x)) }
        } else if capabilities.canSplit {
            { _ in interaction.deleteItem(id: item.id) }
        } else {
            nil
        }
        let secondaryHandler: ((EditorClicks.Click) -> Void)? = if let onBodySecondaryClick {
            { click in onBodySecondaryClick(Double(itemStartX + click.point.x)) }
        } else if capabilities.canSplit {
            { click in
                let laneX = Double(itemStartX + click.point.x)
                let splitTime = NLETimelineGeometry.time(
                    forX: laneX,
                    pixelsPerSecond: pixelsPerSecond,
                    duration: duration
                )
                interaction.split(at: splitTime)
            }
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
                    secondary: secondaryHandler
                )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction {
                interaction.selectItem(id: item.id)
            }
            .help(accessibilityLabel)
    }

    @ViewBuilder
    private func videoItemBody(item: NLEVideoItem, width: CGFloat, emphasise: Bool) -> some View {
        let gapInset: CGFloat = width > 3 ? 1 : 0
        let drawWidth = max(1, width - gapInset)
        let showBadges = !item.effects.isEmpty && width >= 22
        let upperHeight = max(8, height - (showBadges ? badgeStripHeight : 0))

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3)
                .fill(fillColor(for: item))

            // Tiled filmstrip Canvas
            if capabilities.supportsFilmstripThumbnails,
               let req = item.thumbnailRequest,
               let url = req.sourceURL,
               item.kind != .gap,
               item.kind != .chapterCard,
               drawWidth >= 10 {
                filmstripCanvas(item: item, request: req, url: url, width: drawWidth, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .opacity(item.isSelected ? 0.82 : 0.65)
                // Dark readability scrim so titles & bottom badges remain crisp over bright footage
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.55),
                        Color.black.opacity(0.18),
                        Color.black.opacity(showBadges ? 0.68 : 0.25),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }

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

            // Header row: title + speed / duration pills
            if drawWidth >= 28 {
                HStack(spacing: 4) {
                    if drawWidth >= 44 {
                        Text(item.title)
                            .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .shadow(color: .black.opacity(0.75), radius: 1, y: 0.5)
                    }
                    if let summary = item.speedSummary, drawWidth >= 30 {
                        Text(summary.kind == .freeze ? "❄ \(NLETimelineView.formatDurationShort(item.timeRange.duration))" : summary.label)
                            .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 0.5)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                    }
                    Spacer(minLength: 2)
                    if drawWidth >= 90 {
                        Text(NLETimelineView.formatDurationShort(item.timeRange.duration))
                            .font(.system(size: compact ? 8.5 : 9.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(LuttyTheme.primary.opacity(0.9))
                            .lineLimit(1)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 0.5)
                            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, compact ? 2 : 3)
                .frame(width: drawWidth, height: upperHeight, alignment: .topLeading)
            }

            // Per-shot override pip
            if item.hasPerShotOverride, drawWidth >= 12 {
                ZStack {
                    Circle().fill(.black.opacity(0.72)).frame(width: 7, height: 7)
                    Circle().fill(.white.opacity(0.95)).frame(width: 4, height: 4)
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
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    if item.hasWarning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.yellow)
                    }
                }
                .padding(3)
                .frame(width: drawWidth, height: upperHeight, alignment: .bottomTrailing)
            }

            // Border & selection ring
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(
                    item.isSelected
                        ? Color.white
                        : (emphasise ? LuttyTheme.primary.opacity(0.45) : Color.white.opacity(0.16)),
                    lineWidth: item.isSelected ? (emphasise ? 2.5 : 1.5) : 1
                )
        }
        .frame(width: drawWidth, height: height, alignment: .topLeading)
    }

    private func filmstripCanvas(
        item: NLEVideoItem,
        request: NLEThumbnailRequest,
        url: URL,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        let tiles = tileTimes(for: item, request: request, itemWidth: width)
        let loaded = filmstripLoader.thumbnails
        return Canvas { context, size in
            guard !tiles.isEmpty, size.width > 0, size.height > 0 else { return }
            let stepW = size.width / CGFloat(tiles.count)
            for (index, sampleTime) in tiles.enumerated() {
                let key = NLEFilmstripCache.Key(url: url, timeSeconds: sampleTime, isStill: request.isStill)
                guard let cgImage = loaded[key] else { continue }
                let tileRect = CGRect(
                    x: CGFloat(index) * stepW,
                    y: 0,
                    width: stepW + 0.5,
                    height: size.height
                )
                let resolved = context.resolve(Image(decorative: cgImage, scale: 1))
                // Aspect-fill into tileRect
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
        .frame(width: width, height: height)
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
        let count = max(1, min(28, Int(ceil(itemWidth / tileWidth))))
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

    private var sourceSignature: String {
        items.compactMap { $0.thumbnailRequest?.sourceURL?.standardizedFileURL.path }.joined(separator: "|")
    }

    private func computeTileRequests() -> [NLEFilmstripLoader.TileRequest] {
        guard capabilities.supportsFilmstripThumbnails else { return [] }
        let scale = Double(max(1, displayScale))
        var seen: Set<NLEFilmstripCache.Key> = []
        var requests: [NLEFilmstripLoader.TileRequest] = []
        for item in items {
            guard item.kind != .gap,
                  item.kind != .chapterCard,
                  let req = item.thumbnailRequest,
                  let url = req.sourceURL else { continue }
            let rect = NLETimelineGeometry.rect(
                for: item.timeRange,
                pixelsPerSecond: pixelsPerSecond,
                height: Double(height),
                displayScale: scale
            )
            let w = max(2, rect.width)
            guard w >= 10 else { continue }
            for sampleTime in tileTimes(for: item, request: req, itemWidth: w) {
                let tileReq = NLEFilmstripLoader.TileRequest(url: url, timeSeconds: sampleTime, isStill: req.isStill)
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
            return Color.cyan.opacity(item.isSelected ? 0.72 : 0.36)
        case .chapterCard:
            return Color.indigo.opacity(item.isSelected ? 0.72 : 0.42)
        case .still:
            return LuttyTheme.accent.opacity(item.isSelected ? 0.55 : 0.34)
        case .clip, .scene:
            let retimed = item.speedSummary != nil
            return Color.accentColor.opacity(item.isSelected ? 0.76 : retimed ? 0.52 : 0.36)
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
    init(
        items: [NLEVideoItem],
        joins: [NLETransitionItem],
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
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
struct NLESpeedRampSparkline: View {
    let points: [NLESpeedRampSample]

    var body: some View {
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
}

// MARK: - NLETrimHandleView

/// Hover-highlighted leading or trailing trim handle for editable NLE clips/segments.
private struct NLETrimHandleView: View {
    let itemID: String
    let edge: NLETrimEdge
    let height: CGFloat
    let pixelsPerSecond: Double
    let onCommitDelta: (Double) -> Void

    @StateObject private var handleState = HandleState()

    @MainActor
    private final class HandleState: ObservableObject {
        @Published var isHovered = false
        @Published var isDragging = false
    }

    var body: some View {
        Color.clear
            .frame(width: 8, height: height)
            .contentShape(Rectangle())
            .overlay {
                Capsule()
                    .fill(Color.white.opacity(handleState.isDragging ? 1.0 : handleState.isHovered ? 0.85 : 0.0))
                    .frame(width: 2.5, height: max(8, height - 8))
            }
            .onHover { inside in
                handleState.isHovered = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in
                        handleState.isDragging = true
                    }
                    .onEnded { value in
                        handleState.isDragging = false
                        guard pixelsPerSecond > 0 else { return }
                        let delta = Double(value.translation.width) / pixelsPerSecond
                        if delta.isFinite, abs(delta) > 1e-4 {
                            onCommitDelta(delta)
                        }
                    }
            )
            .accessibilityLabel(edge == .leading ? "Trim start" : "Trim end")
            .help(edge == .leading ? "Drag to trim clip start." : "Drag to trim clip end.")
    }
}

// MARK: - NLETransitionJoinView

/// Interactive transition bowtie/bridge rendered at segment joins (`Cut`, `Crossfade`, `Dip to Black`, etc.).
struct NLETransitionJoinView: View {
    let join: NLETransitionItem
    let pixelsPerSecond: Double
    let laneHeight: CGFloat
    var compact: Bool = false
    let canEdit: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onResize: (Double) -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var joinState = JoinState()

    @MainActor
    private final class JoinState: ObservableObject {
        @Published var isHovered = false
        var dragStartDuration: Double?
    }

    var body: some View {
        let scale = Double(max(1, displayScale))
        let joinX = CGFloat(NLETimelineGeometry.x(forTime: join.joinTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let isCut = join.kind == .cut && join.duration <= 0

        Group {
            if isCut {
                cutJoinView(joinX: joinX)
            } else {
                durationJoinView(joinX: joinX, emphasise: emphasise)
            }
        }
        .onHover { joinState.isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(join.kindTitle) transition")
        .accessibilityValue(join.duration > 0 ? NLETimelineView.formatDurationShort(join.duration) : "Instant cut")
        .accessibilityHint(canEdit ? "Click to edit transition or drag edge to resize duration." : "Segment cut point.")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .help(join.duration > 0
              ? "\(join.kindTitle) (\(NLETimelineView.formatDurationShort(join.duration)))"
              : join.kindTitle)
    }

    private func cutJoinView(joinX: CGFloat) -> some View {
        let hovered = joinState.isHovered
        let hitWidth: CGFloat = (hovered || isSelected) ? 16 : 10
        let lineColor = isSelected ? Color.white : Color.white.opacity(hovered ? 0.85 : 0.45)
        return Button(action: onSelect) {
            ZStack {
                Rectangle()
                    .fill(lineColor)
                    .frame(width: isSelected ? 2 : 1, height: laneHeight)
                if hovered || isSelected {
                    Image(systemName: join.icon)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 15)
                        .background(LuttyTheme.raised.opacity(0.95), in: Circle())
                        .overlay {
                            Circle().strokeBorder(isSelected ? Color.white : LuttyTheme.accent, lineWidth: 1)
                        }
                }
            }
            .frame(width: hitWidth, height: laneHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: joinX - hitWidth * 0.5)
    }

    private func durationJoinView(joinX: CGFloat, emphasise: Bool) -> some View {
        let hovered = joinState.isHovered
        let durationWidth = CGFloat(join.duration * pixelsPerSecond)
        let chipWidth: CGFloat = max(compact ? 22 : 28, durationWidth)
        let chipHeight: CGFloat = compact ? min(20, laneHeight - 4) : min(26, laneHeight - 8)
        let yOffset = max(1, (laneHeight - chipHeight) * 0.35)
        let strokeColor: Color = isSelected ? Color.white : (emphasise ? LuttyTheme.primary : transitionTint)
        let strokeWidth: CGFloat = isSelected ? (emphasise ? 2.2 : 1.5) : 1

        return Button(action: onSelect) {
            ZStack {
                transitionShape
                    .fill(transitionTint.opacity(isSelected ? 0.88 : hovered ? 0.78 : 0.62))
                transitionShape
                    .stroke(strokeColor, lineWidth: strokeWidth)
                HStack(spacing: 2) {
                    Image(systemName: join.icon)
                        .font(.system(size: compact ? 8 : 9, weight: .bold))
                        .foregroundStyle(.white)
                    if join.duration > 0, chipWidth >= 42 {
                        Text(NLETimelineView.formatDurationShort(join.duration))
                            .font(.system(size: compact ? 8 : 9, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 3)
            }
            .frame(width: chipWidth, height: chipHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if canEdit {
                Color.clear
                    .frame(width: 6, height: chipHeight)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { _ in
                                if joinState.dragStartDuration == nil {
                                    joinState.dragStartDuration = join.duration
                                }
                            }
                            .onEnded { value in
                                let base = joinState.dragStartDuration ?? join.duration
                                joinState.dragStartDuration = nil
                                guard pixelsPerSecond > 0 else { return }
                                let delta = Double(value.translation.width) / pixelsPerSecond
                                let next = min(5.0, max(0.05, base + delta))
                                onResize(next)
                            }
                    )
            }
        }
        .offset(x: joinX - chipWidth * 0.5, y: yOffset)
    }

    private var transitionShape: AnyShape {
        switch join.kind {
        case .dipToBlack:
            AnyShape(NLEDiamondTransitionShape())
        case .crossfade, .dissolve:
            AnyShape(NLEBowtieTransitionShape())
        case .cut, .slide, .wipe, .beatCut:
            AnyShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private var transitionTint: Color {
        switch join.kind {
        case .cut: .secondary
        case .crossfade, .dissolve: LuttyTheme.accent
        case .dipToBlack: .indigo
        case .slide, .wipe: .teal
        case .beatCut: .mint
        }
    }
}

private struct NLEBowtieTransitionShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let pinch = rect.height * 0.22
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.minY + pinch))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - pinch))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct NLEDiamondTransitionShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

// MARK: - NLEEffectBadgeStrip

/// Scannable bottom strip of active-only effect pills on a video or audio bar.
/// Plain click jumps to the owning inspector section; `⌥`-click toggles bypass when supported.
struct NLEEffectBadgeStrip: View {
    let badges: [NLEEffectBadge]
    let availableWidth: CGFloat
    var compact: Bool = false
    var canToggleBypass: Bool = true
    let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var popoverState = PopoverState()

    @MainActor
    private final class PopoverState: ObservableObject {
        @Published var showingOverflowPopover = false
    }

    var body: some View {
        let layout = visibleLayout()
        let emphasise = differentiateWithoutColor || contrast == .increased

        HStack(spacing: compact ? 2 : 3) {
            ForEach(layout.visible) { badge in
                badgePill(badge, useFullLabel: layout.useFullLabels, emphasise: emphasise)
            }
            if layout.overflowCount > 0 {
                Button {
                    popoverState.showingOverflowPopover.toggle()
                } label: {
                    Text("+\(layout.overflowCount)")
                        .font(.system(size: compact ? 8 : 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, compact ? 3 : 4)
                        .frame(height: compact ? 12 : 15)
                        .background(LuttyTheme.raised.opacity(0.95), in: RoundedRectangle(cornerRadius: 3))
                        .overlay {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(layout.overflowCount) more effects")
                .help("Show all \(badges.count) applied effects on this item.")
                .popover(isPresented: $popoverState.showingOverflowPopover, arrowEdge: .bottom) {
                    overflowPopoverContent
                }
            }
        }
        .frame(maxWidth: availableWidth, alignment: .leading)
    }

    private func badgePill(_ badge: NLEEffectBadge, useFullLabel: Bool, emphasise: Bool) -> some View {
        let color = Self.color(for: badge.category)
        let title = useFullLabel ? badge.label : badge.shortCode
        let tooltip = Self.tooltip(for: badge, canToggleBypass: canToggleBypass)
        let shape = RoundedRectangle(cornerRadius: 3)

        return Button {
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            onSelectBadge(badge, optionHeld)
        } label: {
            HStack(spacing: 2) {
                if emphasise || !compact {
                    Image(systemName: Self.symbol(for: badge.category))
                        .font(.system(size: compact ? 6.5 : 7.5, weight: .bold))
                }
                Text(title)
                    .font(.system(size: compact ? 8 : 9, weight: .semibold))
                    .strikethrough(badge.isBypassed, color: LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .foregroundStyle(badge.isBypassed ? LuttyTheme.secondary : Color.white)
            .padding(.horizontal, compact ? 3 : 4.5)
            .frame(height: compact ? 12 : 15)
            .background {
                shape.fill(color.opacity(badge.isBypassed ? 0.16 : 0.72))
            }
            .overlay {
                if badge.isBypassed {
                    shape.strokeBorder(
                        color.opacity(emphasise ? 0.9 : 0.65),
                        style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])
                    )
                } else if emphasise {
                    shape.strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
                } else {
                    shape.strokeBorder(color.opacity(0.95), lineWidth: 0.75)
                }
            }
            .opacity(badge.isBypassed ? 0.65 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(badge.label), \(badge.category.rawValue) effect")
        .accessibilityValue(badge.isBypassed ? "Bypassed" : badge.detail)
        .accessibilityHint(
            badge.canToggleBypass && canToggleBypass
                ? "Click to open inspector. Option-click to toggle bypass."
                : "Click to open inspector."
        )
        .help(tooltip)
    }

    private var overflowPopoverContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Applied Effects (\(badges.count))")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LuttyTheme.primary)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(badges) { badge in
                    HStack(spacing: 8) {
                        Button {
                            let optionHeld = NSEvent.modifierFlags.contains(.option)
                            popoverState.showingOverflowPopover = false
                            onSelectBadge(badge, optionHeld)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Self.color(for: badge.category))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(badge.label)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .strikethrough(badge.isBypassed)
                                        .foregroundStyle(badge.isBypassed ? LuttyTheme.secondary : LuttyTheme.primary)
                                    Text(badge.detail)
                                        .font(.system(size: 10))
                                        .foregroundStyle(LuttyTheme.secondary)
                                }
                                Spacer(minLength: 6)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if badge.canToggleBypass && canToggleBypass {
                            Button(badge.isBypassed ? "Enable" : "Bypass") {
                                onSelectBadge(badge, true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(10)
        .frame(minWidth: 230, maxWidth: 290)
        .background(LuttyTheme.inspector)
    }

    private struct LayoutResult {
        let visible: [NLEEffectBadge]
        let overflowCount: Int
        let useFullLabels: Bool
    }

    private func visibleLayout() -> LayoutResult {
        guard !badges.isEmpty, availableWidth >= 20 else {
            return LayoutResult(visible: [], overflowCount: badges.count, useFullLabels: false)
        }
        let useFull = availableWidth >= 140
        let estimatedPillWidth: CGFloat = useFull ? (compact ? 52 : 66) : (compact ? 26 : 32)
        let overflowReserve: CGFloat = compact ? 24 : 28
        let maxWithoutOverflow = max(1, Int(floor(availableWidth / estimatedPillWidth)))
        if badges.count <= maxWithoutOverflow {
            return LayoutResult(visible: badges, overflowCount: 0, useFullLabels: useFull)
        }
        let maxWithOverflow = max(0, Int(floor((availableWidth - overflowReserve) / estimatedPillWidth)))
        let shownCount = min(badges.count, max(1, maxWithOverflow))
        return LayoutResult(
            visible: Array(badges.prefix(shownCount)),
            overflowCount: max(0, badges.count - shownCount),
            useFullLabels: useFull && shownCount <= 3
        )
    }

    static func color(for category: NLEEffectBadge.Category) -> Color {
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

    static func symbol(for category: NLEEffectBadge.Category) -> String {
        switch category {
        case .style: "paintpalette.fill"
        case .colour: "slider.horizontal.3"
        case .retouch: "bandage.fill"
        case .mask: "theatermasks.fill"
        case .depth: "camera.aperture"
        case .framing: "crop"
        case .stabilise: "gyroscope"
        case .retime: "gauge.with.needle"
        case .audio: "waveform"
        case .motion: "move.3d"
        case .transition: "arrow.left.arrow.right"
        }
    }

    static func tooltip(for badge: NLEEffectBadge, canToggleBypass: Bool) -> String {
        let section = sectionDisplayName(badge.targetInspectorSection)
        if badge.canToggleBypass && canToggleBypass {
            let toggleVerb = badge.isBypassed ? "enable" : "bypass"
            return "\(badge.detail) — Click to open \(section); ⌥-click to \(toggleVerb)."
        }
        return "\(badge.detail) — Click to open \(section)."
    }

    private static func sectionDisplayName(_ sectionID: String) -> String {
        switch sectionID {
        case "styles.layers": "Style Layers"
        case "styles.controls": "Style Controls"
        case "styles.source": "Source & Auto"
        case "picture.crop": "Crop & Framing"
        case "picture.geometry": "Geometry"
        case "picture.stabilisation": "Stabilisation"
        case "picture.retouch": "Retouch"
        case "picture.depth": "Depth Effects"
        case "timeline.retime": "Segment Speed"
        case "audio.track": "Audio Track"
        case "audio.level": "Audio Level"
        case "audio.cleanup": "Audio Cleanup"
        case "audio.equalizer": "Audio Equalizer"
        case "audio.match": "Match Audio"
        default: sectionID
        }
    }
}

// MARK: - NLEOverlayLaneView

/// Conditional overlay lane rendering text overlay bars, chapter cards, moment marks, and focus keyframes.
struct NLEOverlayLaneView: View {
    let items: [NLEOverlayItem]
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    var compact: Bool = false
    let onSelectItem: (String) -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let scale = Double(max(1, displayScale))
        let emphasise = differentiateWithoutColor || contrast == .increased

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(.black.opacity(0.18))
                .frame(width: contentWidth, height: height)

            ForEach(items) { item in
                if item.category == .focusKeyframe {
                    let t = item.anchorTime ?? item.timeRange.start
                    let cx = CGFloat(NLETimelineGeometry.x(forTime: t, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                    let size: CGFloat = compact ? 8 : 10
                    Button {
                        onSelectItem(item.id)
                    } label: {
                        NLEDiamondTransitionShape()
                            .fill(Color.cyan)
                            .overlay {
                                NLEDiamondTransitionShape()
                                    .stroke(item.isSelected ? Color.white : Color.black.opacity(0.75), lineWidth: 1)
                            }
                            .frame(width: size, height: size)
                    }
                    .buttonStyle(.plain)
                    .offset(x: min(max(0, contentWidth - size), max(0, cx - size * 0.5)), y: (height - size) * 0.5)
                    .accessibilityLabel(item.title)
                    .help(item.detail.map { "\(item.title) (\($0))" } ?? item.title)
                } else {
                    let rect = NLETimelineGeometry.rect(
                        for: item.timeRange,
                        pixelsPerSecond: pixelsPerSecond,
                        height: Double(max(4, height - 2)),
                        displayScale: scale
                    )
                    let itemW = max(8, rect.width)
                    let tint = overlayTint(for: item.category)
                    Button {
                        onSelectItem(item.id)
                    } label: {
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(tint.opacity(item.isEnabled ? (item.isSelected ? 0.72 : 0.42) : 0.16))
                            RoundedRectangle(cornerRadius: 2.5)
                                .strokeBorder(
                                    item.isSelected ? Color.white : (emphasise ? LuttyTheme.primary : tint.opacity(0.85)),
                                    style: StrokeStyle(
                                        lineWidth: item.isSelected ? 1.4 : 0.9,
                                        dash: item.isEnabled ? [] : [2.5, 2]
                                    )
                                )
                            if itemW >= 26 {
                                Text(item.title)
                                    .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold))
                                    .foregroundStyle(item.isEnabled ? .white : LuttyTheme.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.horizontal, 4)
                            }
                        }
                        .frame(width: itemW, height: max(4, height - 2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: rect.minX, y: 1)
                    .accessibilityLabel("\(item.title), \(item.category.rawValue)")
                    .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
                    .help(item.detail.map { "\(item.title) · \($0)" } ?? item.title)
                }
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
    }

    private func overlayTint(for category: NLEOverlayItem.Category) -> Color {
        switch category {
        case .textOverlay: Color(.sRGB, red: 0.74, green: 0.44, blue: 0.88)
        case .chapterCard: Color(.sRGB, red: 0.46, green: 0.56, blue: 0.92)
        case .moment: LuttyTheme.accent
        case .beat: .mint
        case .focusKeyframe: .cyan
        }
    }
}

// MARK: - NLEAudioLaneView

/// Multi-channel waveform lane with passive gain envelope curve, fade-in/out ramps, ducking tint,
/// active-only audio effect badges, and magnetic-snap scrubbing.
struct NLEAudioLaneView: View {
    let items: [NLEAudioItem]
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let canScrub: Bool
    var compact: Bool = false
    var canToggleBypass: Bool = true
    @ObservedObject var state: NLETimelineViewState
    let interaction: NLETimelineActionHandler

    @Environment(\.displayScale) private var displayScale
    @StateObject private var scrubState = NLEScrubGestureState()

    private var badgeStripHeight: CGFloat { compact ? 13 : 16 }

    var body: some View {
        let scale = Double(max(1, displayScale))
        let verticalInset: CGFloat = compact ? 2 : 3
        let drawHeight = max(8, height - verticalInset * 2)

        ZStack(alignment: .topLeading) {
            // 1. Waveform + gain envelope Canvas + scrub gesture
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.black.opacity(0.45))

                if items.isEmpty {
                    Text("No audio")
                        .font(.system(size: compact ? 9.5 : 11))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(items) { item in
                        let rect = NLETimelineGeometry.rect(
                            for: item.timeRange,
                            pixelsPerSecond: pixelsPerSecond,
                            height: Double(drawHeight),
                            displayScale: scale
                        )
                        let w = max(2, rect.width)
                        audioItemCanvas(item: item, width: w, height: drawHeight)
                            .offset(x: rect.minX)
                    }
                }
            }
            .frame(width: contentWidth, height: drawHeight, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard canScrub, duration > 0, pixelsPerSecond > 0 else { return }
                        let rawTime = NLETimelineGeometry.time(
                            forX: Double(value.location.x),
                            pixelsPerSecond: pixelsPerSecond,
                            duration: duration
                        )
                        let snap = NLETimelineGeometry.snap(
                            time: rawTime,
                            targets: snapTargets,
                            pixelsPerSecond: pixelsPerSecond,
                            enabled: snappingEnabled,
                            excludingKinds: [.playhead]
                        )
                        state.activeSnapGuide = snap
                        let resolved = snap?.snappedTime ?? rawTime
                        if !scrubState.isScrubbing {
                            scrubState.isScrubbing = true
                            interaction.scrub(to: resolved, phase: .began)
                        } else {
                            interaction.scrub(to: resolved, phase: .changed)
                        }
                    }
                    .onEnded { value in
                        guard canScrub, duration > 0, pixelsPerSecond > 0 else { return }
                        let rawTime = NLETimelineGeometry.time(
                            forX: Double(value.location.x),
                            pixelsPerSecond: pixelsPerSecond,
                            duration: duration
                        )
                        let snap = NLETimelineGeometry.snap(
                            time: rawTime,
                            targets: snapTargets,
                            pixelsPerSecond: pixelsPerSecond,
                            enabled: snappingEnabled,
                            excludingKinds: [.playhead]
                        )
                        let resolved = snap?.snappedTime ?? rawTime
                        scrubState.isScrubbing = false
                        state.activeSnapGuide = nil
                        interaction.scrub(to: resolved, phase: .ended)
                    }
            )
            .offset(y: verticalInset)

            // 2. Active-only audio effect badges strictly ABOVE scrub gesture
            ForEach(items) { item in
                if !item.effects.isEmpty {
                    let rect = NLETimelineGeometry.rect(
                        for: item.timeRange,
                        pixelsPerSecond: pixelsPerSecond,
                        height: Double(drawHeight),
                        displayScale: scale
                    )
                    let badgeWidth = max(0, rect.width - 24)
                    if badgeWidth >= 24 {
                        NLEEffectBadgeStrip(
                            badges: item.effects,
                            availableWidth: badgeWidth,
                            compact: true,
                            canToggleBypass: canToggleBypass
                        ) { badge, optionHeld in
                            interaction.selectEffectBadge(
                                itemID: item.id,
                                badge: badge,
                                toggleBypass: optionHeld && badge.canToggleBypass && canToggleBypass
                            )
                        }
                        .frame(width: badgeWidth, height: badgeStripHeight, alignment: .leading)
                        .offset(
                            x: rect.minX + 20,
                            y: verticalInset + drawHeight - badgeStripHeight - 1
                        )
                    }
                }
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio waveform")
        .help("Click or drag to scrub the edited timeline.")
    }

    @ViewBuilder
    private func audioItemCanvas(item: NLEAudioItem, width: CGFloat, height: CGFloat) -> some View {
        let hasWaveform = !item.waveformSamples.isEmpty && !item.isRemoved
        let isStereo = hasWaveform && item.channelCount > 1 && !item.secondaryWaveformSamples.isEmpty

        ZStack(alignment: .topLeading) {
            if hasWaveform {
                Canvas { context, size in
                    if item.ducked {
                        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.orange.opacity(0.10)))
                    }
                    if isStereo {
                        let half = (size.height - 1) * 0.5
                        drawChannel(
                            samples: item.waveformSamples,
                            in: CGRect(x: 0, y: 0, width: size.width, height: half),
                            muted: item.isMuted,
                            context: &context
                        )
                        drawChannel(
                            samples: item.secondaryWaveformSamples,
                            in: CGRect(x: 0, y: half + 1, width: size.width, height: half),
                            muted: item.isMuted,
                            context: &context
                        )
                    } else {
                        drawChannel(
                            samples: item.waveformSamples,
                            in: CGRect(origin: .zero, size: size),
                            muted: item.isMuted,
                            context: &context
                        )
                    }

                    // Fade-in & fade-out ramp wedges
                    let itemDuration = max(0.001, item.timeRange.duration)
                    if item.fadeIn > 0 {
                        let fw = min(size.width * 0.5, size.width * CGFloat(item.fadeIn / itemDuration))
                        var fade = Path()
                        fade.move(to: CGPoint(x: 0, y: 0))
                        fade.addLine(to: CGPoint(x: fw, y: 0))
                        fade.addLine(to: CGPoint(x: 0, y: size.height))
                        fade.closeSubpath()
                        context.fill(fade, with: .color(.black.opacity(0.45)))
                    }
                    if item.fadeOut > 0 {
                        let fw = min(size.width * 0.5, size.width * CGFloat(item.fadeOut / itemDuration))
                        var fade = Path()
                        fade.move(to: CGPoint(x: size.width, y: 0))
                        fade.addLine(to: CGPoint(x: size.width - fw, y: 0))
                        fade.addLine(to: CGPoint(x: size.width, y: size.height))
                        fade.closeSubpath()
                        context.fill(fade, with: .color(.black.opacity(0.45)))
                    }

                    // Passive gain envelope curve
                    if item.gainEnvelope.count >= 2 {
                        let hasVariation = item.gainEnvelope.contains { abs($0.gainLinear - 1.0) > 0.01 }
                        if hasVariation {
                            var envPath = Path()
                            for (index, pt) in item.gainEnvelope.enumerated() {
                                let rel = (pt.time - item.timeRange.start) / itemDuration
                                let x = CGFloat(min(1, max(0, rel))) * size.width
                                // Map gainLinear 0.0 -> bottom, 1.0 -> mid, 2.0 -> top
                                let norm = min(1.0, max(0.0, pt.gainLinear / 2.0))
                                let y = size.height - 2 - CGFloat(norm) * max(1, size.height - 4)
                                if index == 0 {
                                    envPath.move(to: CGPoint(x: x, y: y))
                                } else {
                                    envPath.addLine(to: CGPoint(x: x, y: y))
                                }
                            }
                            context.stroke(
                                envPath,
                                with: .color(Color.yellow.opacity(item.isMuted ? 0.35 : 0.85)),
                                lineWidth: 1.25
                            )
                        }
                    }
                }
                .frame(width: width, height: height)

                // Channel labels (L/R or M)
                if width >= 28 {
                    if isStereo {
                        VStack(spacing: 1) {
                            channelTag("L")
                            Spacer(minLength: 0)
                            channelTag("R")
                        }
                        .padding(.leading, 3)
                        .padding(.vertical, 2)
                        .frame(height: height, alignment: .leading)
                        .allowsHitTesting(false)
                    } else {
                        channelTag("M")
                            .padding(.leading, 3)
                            .frame(height: height, alignment: .leading)
                            .allowsHitTesting(false)
                    }
                }
            } else {
                Text(item.isRemoved ? "Audio removed" : (item.statusMessage ?? "No audio"))
                    .font(.system(size: compact ? 10 : 11))
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func channelTag(_ label: String) -> some View {
        Text(label)
            .font(.system(size: compact ? 8 : 9.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(LuttyTheme.primary.opacity(0.9))
            .padding(.horizontal, 2.5)
            .padding(.vertical, 0.5)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 2.5))
    }

    private func drawChannel(
        samples: [Float],
        in rect: CGRect,
        muted: Bool,
        context: inout GraphicsContext
    ) {
        guard !samples.isEmpty, rect.width > 0, rect.height > 1 else { return }
        let centerY = rect.midY
        let stepX = rect.width / CGFloat(samples.count)
        var baseline = Path()
        baseline.move(to: CGPoint(x: rect.minX, y: centerY))
        baseline.addLine(to: CGPoint(x: rect.maxX, y: centerY))
        context.stroke(baseline, with: .color(.secondary.opacity(0.28)), lineWidth: 1)

        var peaks = Path()
        let maxHalf = max(1, rect.height * 0.5 - 1)
        for (index, sample) in samples.enumerated() where sample > 0 {
            let x = rect.minX + (CGFloat(index) + 0.5) * stepX
            let halfH = min(1, CGFloat(sample)) * maxHalf
            peaks.move(to: CGPoint(x: x, y: centerY - halfH))
            peaks.addLine(to: CGPoint(x: x, y: centerY + halfH))
        }
        context.stroke(
            peaks,
            with: .color(muted ? .secondary.opacity(0.45) : .mint.opacity(0.82)),
            lineWidth: max(1, min(3, stepX * 0.67))
        )
    }
}

// MARK: - NLEPlayheadOverlay

/// Continuous vertical playhead line and live magnetic snap guide spanning all mounted lanes.
struct NLEPlayheadOverlay: View {
    let playheadTime: Double
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    var snapGuide: NLESnapResult? = nil

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let scale = Double(max(1, displayScale))
        ZStack(alignment: .topLeading) {
            if let snap = snapGuide, duration > 0, pixelsPerSecond > 0 {
                let sx = min(
                    max(0, contentWidth - 1.5),
                    CGFloat(NLETimelineGeometry.x(forTime: snap.snappedTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                )
                Rectangle()
                    .fill(Color.orange.opacity(0.9))
                    .frame(width: 1.5, height: height)
                    .offset(x: sx)
            }

            if duration > 0, pixelsPerSecond > 0 {
                let px = min(
                    max(0, contentWidth - 1),
                    CGFloat(NLETimelineGeometry.x(forTime: playheadTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                )
                Rectangle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 1.25, height: height)
                    .offset(x: px)
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Gesture State Boxes (CLT-safe, no SwiftUIMacros @State)

@MainActor
final class NLEPinchGestureState: ObservableObject {
    var basePPS: Double?
}

@MainActor
private final class NLEScrubGestureState: ObservableObject {
    var isScrubbing = false
}
