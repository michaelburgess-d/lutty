import AppKit
import LuttyCore
import SwiftUI

// MARK: - NLETimelineLayout & Horizontal Scroll Bridge

enum NLETimelineLayout {
    static let compactBadgeStripHeight: CGFloat = 14
    static let standardBadgeStripHeight: CGFloat = 18
}

/// Bridges an enclosing AppKit `NSScrollView` inside a SwiftUI horizontal `ScrollView` with
/// `NLETimelineViewState` so zoom anchoring, playhead auto-follow, and windowed canvas rendering
/// stay synchronized on macOS 14+ without feedback loops.
struct NLEHorizontalScrollBridge: NSViewRepresentable {
    let state: NLETimelineViewState
    let pendingScrollOffset: CGFloat?

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onAttach = { [weak coordinator = context.coordinator] attached in
            coordinator?.attachIfNeeded(from: attached)
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.state = state
        context.coordinator.attachIfNeeded(from: nsView)
        context.coordinator.applyPendingScrollIfNeeded(targetOffset: pendingScrollOffset)
    }

    static func dismantleNSView(_ nsView: BridgeView, coordinator: Coordinator) {
        coordinator.detachObservers()
    }

    final class BridgeView: NSView {
        var onAttach: ((NSView) -> Void)?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            onAttach?(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var state: NLETimelineViewState?
        private weak var scrollView: NSScrollView?
        private var isProgrammaticScroll = false

        init(state: NLETimelineViewState) {
            self.state = state
        }

        func attachIfNeeded(from view: NSView) {
            guard let found = findEnclosingScrollView(from: view) else { return }
            if scrollView === found { return }
            detachObservers()
            scrollView = found
            found.contentView.postsBoundsChangedNotifications = true

            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(boundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: found.contentView
            )
            center.addObserver(
                self,
                selector: #selector(willStartLiveScroll(_:)),
                name: NSScrollView.willStartLiveScrollNotification,
                object: found
            )
            center.addObserver(
                self,
                selector: #selector(didEndLiveScroll(_:)),
                name: NSScrollView.didEndLiveScrollNotification,
                object: found
            )

            handleBoundsDidChange()
        }

        @objc private func boundsDidChange(_ notification: Notification) {
            handleBoundsDidChange()
        }

        @objc private func willStartLiveScroll(_ notification: Notification) {
            state?.isUserScrolling = true
        }

        @objc private func didEndLiveScroll(_ notification: Notification) {
            state?.isUserScrolling = false
            handleBoundsDidChange()
        }

        func applyPendingScrollIfNeeded(targetOffset: CGFloat?) {
            guard let targetOffset, let scrollView else { return }
            let docWidth = scrollView.documentView?.bounds.width ?? 0
            let clipWidth = scrollView.contentView.bounds.width
            let maxOffset = max(0, docWidth - clipWidth)
            let clamped = min(maxOffset, max(0, targetOffset))
            let currentOrigin = scrollView.contentView.bounds.origin

            isProgrammaticScroll = true
            scrollView.contentView.setBoundsOrigin(NSPoint(x: clamped, y: currentOrigin.y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false

            DispatchQueue.main.async { [weak self] in
                guard let self, let state = self.state else { return }
                if abs(state.scrollOffset - clamped) > 0.5 {
                    state.scrollOffset = clamped
                }
                if state.pendingScrollOffset == targetOffset {
                    state.pendingScrollOffset = nil
                }
            }
        }

        private func handleBoundsDidChange() {
            guard !isProgrammaticScroll, let scrollView, let state else { return }
            let x = max(0, scrollView.contentView.bounds.origin.x)
            guard abs(state.scrollOffset - x) > 0.5 else { return }
            DispatchQueue.main.async { [weak state] in
                guard let state else { return }
                if abs(state.scrollOffset - x) > 0.5 {
                    state.scrollOffset = x
                }
            }
        }

        private func findEnclosingScrollView(from view: NSView) -> NSScrollView? {
            if let direct = view.enclosingScrollView { return direct }
            var cursor = view.superview
            while let current = cursor {
                if let sv = current as? NSScrollView { return sv }
                cursor = current.superview
            }
            return nil
        }

        func detachObservers() {
            NotificationCenter.default.removeObserver(self)
            scrollView = nil
        }
    }
}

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

                Rectangle()
                    .fill(LuttyTheme.divider)
                    .frame(width: 1, height: totalTracksHeight)
                    .accessibilityHidden(true)

                // Synchronized horizontal scroll track stack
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
                            NLEHorizontalScrollBridge(
                                state: state,
                                pendingScrollOffset: state.pendingScrollOffset
                            )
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
                    .gesture(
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

/// File-scope hover state for compact vertical-rail timeline buttons (avoids `@State` under CLT).
@MainActor
private final class NLECompactRailHoverState: ObservableObject {
    @Published var isHovered = false
}

/// Compact borderless icon/text cell used in the 2×2 vertical LHS timeline rail (`25 × 18 pt`).
@MainActor
private struct NLECompactRailCell<Label: View>: View {
    let active: Bool
    let action: () -> Void
    let label: () -> Label
    @StateObject private var hover = NLECompactRailHoverState()

    init(
        active: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.active = active
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 25, height: 18)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LuttyTheme.accent.opacity(0.18))
                    } else if hover.isHovered {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
    }
}

/// Compact zoom (`-`, `Fit`, optional static `"180%"` readout, `+`) and magnetic `Snapping` toggle controls
/// shared by `NLETimelineView`, `WorkspaceTray`, and `CompositeTimeline` (`UX-090`).
///
/// When `verticalGrid` is `true`, lays out as a sleek 2×2 vertical LHS rail (`52 × 38 pt`) matching
/// `MediaSelector`'s left edge rail rather than a wide horizontal row.
struct NLEZoomToolbarControls: View {
    @ObservedObject var state: NLETimelineViewState
    let duration: Double
    var frameRate: Double = 30.0
    var canZoom: Bool = true
    var canSnap: Bool = true
    var compact: Bool = false
    var verticalGrid: Bool = false
    var anchorTimeProvider: (() -> Double)? = nil

    var body: some View {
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
                canZoomIn: canZoomIn,
                snapEnabled: snapEnabled,
                zoomPercent: zoomPercent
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
        canZoomIn: Bool,
        snapEnabled: Bool,
        zoomPercent: String?
    ) -> some View {
        let fitTooltipDetail = zoomPercent.map {
            "Fit the full edited timeline to the available width (currently \($0))."
        } ?? "Fit the full edited timeline to the available width."

        return VStack(spacing: 2) {
            HStack(spacing: 2) {
                NLECompactRailCell {
                    state.zoomOut(
                        duration: duration,
                        viewportWidth: state.lastViewportWidth,
                        frameRate: frameRate,
                        anchorTime: state.hoveredTime ?? anchorTimeProvider?()
                    )
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LuttyTheme.primary)
                }
                .disabled(!zoomEnabled || state.isFitted)
                .opacity(zoomEnabled && !state.isFitted ? 1 : 0.38)
                .accessibilityLabel("Zoom Out Timeline")
                .optionTooltip("Zoom Out Timeline", detail: "Show more of the timeline at once.")

                NLECompactRailCell {
                    state.zoomIn(
                        duration: duration,
                        viewportWidth: state.lastViewportWidth,
                        frameRate: frameRate,
                        anchorTime: state.hoveredTime ?? anchorTimeProvider?()
                    )
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LuttyTheme.primary)
                }
                .disabled(!canZoomIn)
                .opacity(canZoomIn ? 1 : 0.38)
                .accessibilityLabel("Zoom In Timeline")
                .optionTooltip("Zoom In Timeline", detail: "Magnify the timeline for frame-accurate inspection.")
            }

            HStack(spacing: 2) {
                NLECompactRailCell(active: state.isFitted) {
                    state.fitToView()
                } label: {
                    Text("Fit")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(state.isFitted ? LuttyTheme.accent : LuttyTheme.primary)
                        .lineLimit(1)
                }
                .disabled(!zoomEnabled)
                .opacity(zoomEnabled ? 1 : 0.38)
                .accessibilityLabel("Fit Timeline to View")
                .accessibilityValue(zoomPercent ?? "Fit")
                .optionTooltip("Fit Timeline", detail: fitTooltipDetail)

                NLECompactRailCell(active: state.snappingEnabled) {
                    state.toggleSnapping()
                } label: {
                    Image(systemName: "magnet")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(state.snappingEnabled ? LuttyTheme.accent : LuttyTheme.secondary)
                }
                .disabled(!snapEnabled)
                .opacity(snapEnabled ? 1 : 0.38)
                .accessibilityLabel("Magnetic Snapping")
                .accessibilityValue(state.snappingEnabled ? "On" : "Off")
                .optionTooltip(
                    "Magnetic Snapping",
                    detail: state.snappingEnabled
                        ? "Snaps the playhead and edits to cuts, moments, overlays and beats."
                        : "Magnetic snapping is off. Click to snap the playhead and edits to cuts, moments, overlays and beats."
                )
            }
        }
        .frame(width: 52, height: 38)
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
            .optionTooltip("Zoom Out Timeline", detail: "Show more of the timeline at once.")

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
            .optionTooltip("Fit Timeline", detail: "Fit the full edited timeline to the available width.")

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
            .optionTooltip("Zoom In Timeline", detail: "Magnify the timeline for frame-accurate inspection.")

            Button {
                state.toggleSnapping()
            } label: {
                Image(systemName: "magnet")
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
                    : "Magnetic snapping is off. Click to snap the playhead and edits to cuts, moments, overlays and beats."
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
    var viewportWidth: CGFloat = 0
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
    @GestureState private var isDraggingScrub = false

    var body: some View {
        let scale = Double(max(1, displayScale))
        let effectiveViewport = viewportWidth > 0 ? viewportWidth : state.lastViewportWidth
        let visibleRange = state.visibleTimeRange(
            duration: duration,
            viewportWidth: effectiveViewport,
            frameRate: frameRate,
            overscanPoints: 256
        )
        let window = state.visibleXWindow(
            contentWidth: contentWidth,
            viewportWidth: effectiveViewport,
            overscanPoints: 256
        )
        let capHalf: CGFloat = compact ? 3.5 : 4.5
        let capHeight: CGFloat = compact ? 5 : 6.5

        ZStack(alignment: .topLeading) {
            // Subtle ruler background & bottom hairline
            Rectangle()
                .fill(Color.black.opacity(0.20))
                .frame(width: contentWidth, height: height)
                .allowsHitTesting(false)
            Rectangle()
                .fill(LuttyTheme.divider.opacity(0.75))
                .frame(width: contentWidth, height: 1)
                .offset(y: max(0, height - 1))
                .allowsHitTesting(false)

            // Windowed static ticks Canvas (never invalidated by 60 fps playhead or hover moves)
            if window.width > 0 {
                NLETimelineRulerTicksCanvas(
                    duration: duration,
                    frameRate: frameRate,
                    pixelsPerSecond: pixelsPerSecond,
                    visibleRange: visibleRange,
                    windowStartX: window.startX,
                    windowWidth: window.width,
                    totalContentWidth: contentWidth,
                    height: height,
                    beatGrid: beatGrid,
                    compact: compact,
                    displayScale: scale
                )
                .offset(x: window.startX)
                .allowsHitTesting(false)
            }

            // Lightweight hover hairline overlay
            if let hovered = state.hoveredTime, duration > 0, pixelsPerSecond > 0, hovered >= 0, hovered <= duration {
                let hx = CGFloat(NLETimelineGeometry.x(forTime: hovered, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                Rectangle()
                    .fill(LuttyTheme.accent.opacity(0.75))
                    .frame(width: 1, height: height)
                    .offset(x: hx)
                    .allowsHitTesting(false)
            }

            // Lightweight moving playhead cap triangle overlay
            if duration > 0, pixelsPerSecond > 0 {
                let px = min(
                    max(0, contentWidth - 1),
                    CGFloat(NLETimelineGeometry.x(forTime: playheadTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                )
                NLEPlayheadCapShape()
                    .fill(Color.white)
                    .frame(width: capHalf * 2, height: capHeight)
                    .offset(x: px - capHalf, y: height - capHeight)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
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
                .updating($isDraggingScrub) { _, dragging, _ in
                    dragging = true
                }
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
                    scrubState.lastTime = resolvedTime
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
                    scrubState.lastTime = resolvedTime
                    scrubState.isScrubbing = false
                    state.activeSnapGuide = nil
                    onScrub(resolvedTime, .ended)
                }
        )
        .onChange(of: isDraggingScrub) { wasDragging, nowDragging in
            if wasDragging && !nowDragging && scrubState.isScrubbing {
                scrubState.isScrubbing = false
                state.activeSnapGuide = nil
                onScrub(scrubState.lastTime, .ended)
            }
        }
        .onDisappear {
            if scrubState.isScrubbing {
                scrubState.isScrubbing = false
                state.activeSnapGuide = nil
                onScrub(scrubState.lastTime, .ended)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline ruler")
        .accessibilityValue(NLETimelineView.formatTimecode(playheadTime))
        .help("Click or drag along the ruler to scrub.")
    }
}

private struct NLETimelineRulerTicksCanvas: View {
    let duration: Double
    let frameRate: Double
    let pixelsPerSecond: Double
    let visibleRange: NLETimeRange
    let windowStartX: CGFloat
    let windowWidth: CGFloat
    let totalContentWidth: CGFloat
    let height: CGFloat
    let beatGrid: [Double]?
    let compact: Bool
    let displayScale: Double

    var body: some View {
        Canvas { context, size in
            guard duration > 0, pixelsPerSecond > 0 else { return }

            let ticks = NLETimelineGeometry.rulerTicks(
                duration: duration,
                frameRate: frameRate,
                pixelsPerSecond: pixelsPerSecond,
                visibleRange: visibleRange
            )

            let majorTickHeight: CGFloat = compact ? 6 : 8
            let minorTickHeight: CGFloat = compact ? 3 : 4
            let labelFontSize: CGFloat = compact ? 8.5 : 9.5

            for tick in ticks {
                let globalX = CGFloat(NLETimelineGeometry.x(
                    forTime: tick.time,
                    pixelsPerSecond: pixelsPerSecond,
                    displayScale: displayScale
                ))
                let tx = globalX - windowStartX
                guard tx >= -2, tx <= size.width + 2 else { continue }
                let tickH = tick.isMajor ? majorTickHeight : minorTickHeight
                var line = Path()
                line.move(to: CGPoint(x: tx, y: size.height - tickH))
                line.addLine(to: CGPoint(x: tx, y: size.height))
                context.stroke(
                    line,
                    with: .color(tick.isMajor ? LuttyTheme.secondary.opacity(0.75) : LuttyTheme.secondary.opacity(0.32)),
                    lineWidth: 1
                )
                if tick.isMajor, let label = tick.label, globalX < totalContentWidth - 28 {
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

            if let beats = beatGrid, !beats.isEmpty {
                for beat in beats where beat >= visibleRange.start && beat <= visibleRange.end {
                    let globalX = CGFloat(NLETimelineGeometry.x(
                        forTime: beat,
                        pixelsPerSecond: pixelsPerSecond,
                        displayScale: displayScale
                    ))
                    let bx = globalX - windowStartX
                    guard bx >= -1, bx <= size.width + 1 else { continue }
                    var beatLine = Path()
                    beatLine.move(to: CGPoint(x: bx, y: size.height - (compact ? 4 : 6)))
                    beatLine.addLine(to: CGPoint(x: bx, y: size.height))
                    context.stroke(beatLine, with: .color(Color.mint.opacity(0.7)), lineWidth: 1.25)
                }
            }
        }
        .frame(width: windowWidth, height: height)
    }
}

private struct NLEPlayheadCapShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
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
    var viewportWidth: CGFloat = 0
    let height: CGFloat
    let capabilities: NLETimelineCapabilities
    var compact: Bool = false
    var singleClipDifferenceBadges: Bool = false
    var fileWideEffects: [NLEEffectBadge] = []
    var snapTargets: [NLESnapTarget] = []
    var snappingEnabled: Bool = true
    var emptyLaneHint: String? = nil
    @ObservedObject var state: NLETimelineViewState
    @ObservedObject var filmstripLoader: NLEFilmstripLoader
    let interaction: NLETimelineActionHandler
    var itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil
    var onBodySingleClick: ((Double) -> Void)? = nil
    var onBodyDoubleClick: ((Double) -> Void)? = nil
    var onBodyDoubleClickItem: ((NLEVideoItem) -> Void)? = nil
    var onBodySecondaryClick: ((Double) -> Void)? = nil
    var itemContextMenu: ((NLEVideoItem) -> AnyView)? = nil
    var emptyLaneContextMenu: (() -> AnyView)? = nil
    var itemNativeMenu: (@MainActor (NLEVideoItem) -> NSMenu?)? = nil
    var emptyLaneNativeMenu: (@MainActor () -> NSMenu?)? = nil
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
        viewportWidth: CGFloat = 0,
        height: CGFloat,
        capabilities: NLETimelineCapabilities,
        compact: Bool = false,
        singleClipDifferenceBadges: Bool = false,
        fileWideEffects: [NLEEffectBadge] = [],
        snapTargets: [NLESnapTarget] = [],
        snappingEnabled: Bool = true,
        emptyLaneHint: String? = nil,
        state: NLETimelineViewState,
        filmstripLoader: NLEFilmstripLoader,
        interaction: NLETimelineActionHandler,
        itemAccessibilityLabel: ((NLEVideoItem) -> String)? = nil,
        onBodySingleClick: ((Double) -> Void)? = nil,
        onBodyDoubleClick: ((Double) -> Void)? = nil,
        onBodyDoubleClickItem: ((NLEVideoItem) -> Void)? = nil,
        onBodySecondaryClick: ((Double) -> Void)? = nil,
        itemContextMenu: ((NLEVideoItem) -> AnyView)? = nil,
        emptyLaneContextMenu: (() -> AnyView)? = nil,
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
        self.emptyLaneHint = emptyLaneHint
        self.state = state
        self.filmstripLoader = filmstripLoader
        self.interaction = interaction
        self.itemAccessibilityLabel = itemAccessibilityLabel
        self.onBodySingleClick = onBodySingleClick
        self.onBodyDoubleClick = onBodyDoubleClick
        self.onBodyDoubleClickItem = onBodyDoubleClickItem
        self.onBodySecondaryClick = onBodySecondaryClick
        self.itemContextMenu = itemContextMenu
        self.emptyLaneContextMenu = emptyLaneContextMenu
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

    var body: some View {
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
        let showTeachingHint = emptyLaneHint != nil && items.count == 1 && items.first?.kind == .clip
            && displayedBadges(for: items[0]).isEmpty && fileWideEffects.isEmpty && contentWidth >= 180

        ZStack(alignment: .topLeading) {
            // 1. Base lane background (with empty-lane context menu when provided, UX-081)
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.6))
                .frame(width: contentWidth, height: height)
                .nleContextMenu(native: emptyLaneNativeMenu, fallback: emptyLaneContextMenu)

            // 2. Proportional video items (visuals + inset upper-body gesture surface, badges strictly above)
            ForEach(items) { item in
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
                let hasTrimHandles = capabilities.canTrim
                    && Double(itemWidth) >= NLETimelineGeometry.defaultMinimumTrimItemWidth
                    && item.kind != .gap
                let leadingInset = max(hasTrimHandles ? CGFloat(8) : CGFloat(0), joinInset(forEdgeOf: item, isLeading: true))
                let trailingInset = max(hasTrimHandles ? CGFloat(8) : CGFloat(0), joinInset(forEdgeOf: item, isLeading: false))
                let gestureWidth = max(0, itemWidth - leadingInset - trailingInset)
                let isHoverHighlighted = state.highlightedItemID == item.id

                ZStack(alignment: .topLeading) {
                    // Decorative visual body (never swallows clicks)
                    videoItemBody(
                        item: item,
                        itemMinX: rect.minX,
                        width: itemWidth,
                        windowStartX: window.startX,
                        windowEndX: window.startX + window.width,
                        emphasise: emphasise,
                        isHoverHighlighted: isHoverHighlighted,
                        displayedBadgesCount: itemBadges.count
                    )
                    .allowsHitTesting(false)

                    // Upper-body interactive gesture region inset away from trim handles and joins
                    if gestureWidth > 0 {
                        itemBodyGestureSurface(
                            item: item,
                            itemStartX: rect.minX + leadingInset,
                            width: gestureWidth,
                            bodyHeight: upperBodyHeight,
                            accessibilityLabel: a11yLabel
                        )
                        .offset(x: leadingInset)
                    }

                    // Trim handles with snapping and live readout tooltip (`UX-080`)
                    if hasTrimHandles {
                        NLETrimHandleView(
                            itemID: item.id,
                            itemTitle: item.title,
                            itemRange: item.timeRange,
                            isFreeze: item.kind == .freeze,
                            edge: .leading,
                            duration: duration,
                            height: upperBodyHeight,
                            pixelsPerSecond: pixelsPerSecond,
                            snapTargets: snapTargets,
                            snappingEnabled: snappingEnabled,
                            state: state,
                            onCommitDelta: { delta in
                                interaction.trimEdge(id: item.id, edge: .leading, delta: delta)
                            }
                        )
                        NLETrimHandleView(
                            itemID: item.id,
                            itemTitle: item.title,
                            itemRange: item.timeRange,
                            isFreeze: item.kind == .freeze,
                            edge: .trailing,
                            duration: duration,
                            height: upperBodyHeight,
                            pixelsPerSecond: pixelsPerSecond,
                            snapTargets: snapTargets,
                            snappingEnabled: snappingEnabled,
                            state: state,
                            onCommitDelta: { delta in
                                interaction.trimEdge(id: item.id, edge: .trailing, delta: delta)
                            }
                        )
                        .offset(x: max(0, itemWidth - 8))
                    }

                    // Bottom per-shot effect badge strip — layered strictly ABOVE body gestures!
                    if showBadges {
                        NLEEffectBadgeStrip(
                            badges: itemBadges,
                            availableWidth: max(0, itemWidth - 4),
                            compact: compact,
                            canToggleBypass: capabilities.canToggleEffectBypass,
                            preserveTimeBadges: singleClipDifferenceBadges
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

            // 2b. File-wide effect badges rendered ONCE at the leading lane head (`UX-084`)
            if singleClipDifferenceBadges, !fileWideEffects.isEmpty, contentWidth >= 48 {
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

            // 2c. Quiet teaching hint on an unedited single-shot clip (`UX-080`)
            if showTeachingHint, let hint = emptyLaneHint {
                Text(hint)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.primary.opacity(0.72))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(LuttyTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    .frame(width: contentWidth, height: height, alignment: .bottom)
                    .padding(.bottom, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            // 3. Optional coverage / keyframe overlay slot (top 4 pt bar, non-interactive)
            coverageOverlay()
                .allowsHitTesting(false)

            // 4. Optional suggested cuts slot
            suggestedCutsOverlay()

            // 5. Transition / cut joins layered strictly ABOVE segment body gestures (`UX-080`, `UX-090`)
            ForEach(joins) { join in
                let canRemoveCut = join.kind == .cut && join.duration <= 0 && capabilities.canTrim
                NLETransitionJoinView(
                    join: join,
                    pixelsPerSecond: pixelsPerSecond,
                    laneHeight: height,
                    hitHeight: joinHitHeight,
                    compact: compact,
                    canEdit: join.isEditable && capabilities.canEditTransitions,
                    canRemoveCut: canRemoveCut,
                    isSelected: join.isSelected || state.selectedTransitionID == join.id,
                    onSelect: {
                        state.selectedTransitionID = join.id
                        interaction.selectTransition(id: join.id)
                    },
                    onResize: { newDuration in
                        interaction.resizeTransition(id: join.id, duration: newDuration)
                    },
                    onRemoveCut: canRemoveCut ? {
                        interaction.removeCut(joinID: join.id)
                    } : nil
                )
            }

            // 6. Live floating trim readout while dragging an edge or rolling a cut (`UX-080`)
            if let trimTooltip = state.activeTrimTooltip {
                Text(trimTooltip)
                    .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(LuttyTheme.raised.opacity(0.95), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(LuttyTheme.accent.opacity(0.75), lineWidth: 1)
                    }
                    .frame(width: contentWidth, alignment: .top)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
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

    @ViewBuilder
    private func itemBodyGestureSurface(
        item: NLEVideoItem,
        itemStartX: CGFloat,
        width: CGFloat,
        bodyHeight: CGFloat,
        accessibilityLabel: String
    ) -> some View {
        let hasContextMenu = itemNativeMenu != nil || itemContextMenu != nil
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
                    secondary: secondaryHandler
                )
            }
            .nleContextMenu(
                native: itemNativeMenu.map { build in { @MainActor in build(item) } },
                fallback: itemContextMenu.map { build in { build(item) } }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction {
                interaction.selectItem(id: item.id)
            }
            .help(accessibilityLabel)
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
        displayedBadgesCount: Int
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

            // Windowed tiled filmstrip Canvas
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

            // Header row: title + speed/duration pill (UX-086: freeze shows its duration ONCE, no duplicate pill!)
            if drawWidth >= 28 {
                HStack(spacing: 4) {
                    if drawWidth >= 44 {
                        Text(item.title)
                            .font(LuttyTheme.captionFont.weight(item.isSelected ? .bold : .semibold))
                            .foregroundStyle(item.isSelected ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .shadow(color: LuttyTheme.canvas.opacity(0.8), radius: 1, y: 0.5)
                    }
                    if item.kind != .freeze, let summary = item.speedSummary, drawWidth >= 30 {
                        Text(summary.label)
                            .font(LuttyTheme.captionFont.weight(.semibold).monospaced())
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 0.5)
                            .background(LuttyTheme.canvas.opacity(0.62), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    }
                    Spacer(minLength: 2)
                    if item.kind != .freeze && item.kind != .gap, drawWidth >= 90 {
                        Text(NLETimelineView.formatDurationShort(item.timeRange.duration))
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.primary.opacity(0.9))
                            .lineLimit(1)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 0.5)
                            .background(LuttyTheme.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, compact ? 2 : 3)
                .frame(width: drawWidth, height: upperHeight, alignment: .topLeading)
            }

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
                            .foregroundStyle(Color.yellow)
                    }
                }
                .padding(3)
                .frame(width: drawWidth, height: upperHeight, alignment: .bottomTrailing)
            }

            // Hover-target highlight when hovering Delete Shot / Shot Speed (`UX-082`)
            if isHoverHighlighted {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(LuttyTheme.accent.opacity(0.18))
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(LuttyTheme.accent, lineWidth: 2)
            }

            // Persistent selection accent outline (`UX-082`)
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(
                    item.isSelected
                        ? LuttyTheme.accent
                        : (emphasise ? LuttyTheme.primary.opacity(0.45) : LuttyTheme.primary.opacity(0.16)),
                    lineWidth: item.isSelected ? (emphasise ? 2.5 : 2) : 1
                )
        }
        .frame(width: drawWidth, height: height, alignment: .topLeading)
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
            Canvas { context, size in
                guard !tiles.isEmpty, width > 0, size.width > 0, size.height > 0 else { return }
                let stepW = width / CGFloat(tiles.count)
                let firstIdx = max(0, Int(floor(localStartX / stepW)))
                let lastIdx = min(tiles.count - 1, Int(ceil((localStartX + size.width) / stepW)))
                guard firstIdx <= lastIdx else { return }
                for index in firstIdx...lastIdx {
                    let sampleTime = tiles[index]
                    let key = NLEFilmstripCache.Key(url: url, timeSeconds: sampleTime, isStill: request.isStill)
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

    private var sourceSignature: String {
        Set(items.compactMap { $0.thumbnailRequest?.sourceURL?.standardizedFileURL.path })
            .sorted()
            .joined(separator: "|")
    }

    private func computeTileRequests(visibleRange: NLETimeRange) -> [NLEFilmstripLoader.TileRequest] {
        guard capabilities.supportsFilmstripThumbnails else { return [] }
        let scale = Double(max(1, displayScale))
        var seen: Set<NLEFilmstripCache.Key> = []
        var requests: [NLEFilmstripLoader.TileRequest] = []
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
            for (idx, sampleTime) in samples.enumerated() {
                if !visibleRange.isEmpty, itemSpan > 0, count > 1 {
                    let tileStart = item.timeRange.start + itemSpan * (Double(idx) / Double(count))
                    let tileEnd = item.timeRange.start + itemSpan * (Double(idx + 1) / Double(count))
                    if tileEnd < visibleRange.start || tileStart > visibleRange.end {
                        continue
                    }
                }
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

    @StateObject private var popoverState = PopoverState()

    @MainActor
    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    var body: some View {
        let styleBadges = badges.filter { $0.category == .style }
        let useCollapsedSummary = compact || availableWidth < 180
        if useCollapsedSummary {
            Button {
                popoverState.isPresented.toggle()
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
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show all \(badges.count) effects")
            .help("File-wide effects applied across the whole clip. Click to inspect or bypass.")
            .popover(isPresented: $popoverState.isPresented, arrowEdge: .bottom) {
                NLEEffectOverflowPopover(
                    title: "File Effects (\(badges.count))",
                    badges: badges,
                    styleIndices: styleIndexMap(styleBadges),
                    canToggleBypass: canToggleBypass
                ) { badge, optionHeld in
                    popoverState.isPresented = false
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

// MARK: - NLETrimHandleView

/// Hover-highlighted leading or trailing trim handle for editable NLE clips/segments (`UX-080`).
/// Supports magnetic snapping and live floating trim readout tooltips.
private struct NLETrimHandleView: View {
    let itemID: String
    let itemTitle: String
    let itemRange: NLETimeRange
    let isFreeze: Bool
    let edge: NLETrimEdge
    let duration: Double
    let height: CGFloat
    let pixelsPerSecond: Double
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    @ObservedObject var state: NLETimelineViewState
    let onCommitDelta: (Double) -> Void

    @StateObject private var handleState = HandleState()

    @MainActor
    private final class HandleState: ObservableObject {
        @Published var isHovered = false
        @Published var isDragging = false
        private var cursorPushed = false

        func setCursorPushed(_ pushed: Bool) {
            if pushed && !cursorPushed {
                NSCursor.resizeLeftRight.push()
                cursorPushed = true
            } else if !pushed && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
    }

    var body: some View {
        Color.clear
            .frame(width: 8, height: height)
            .contentShape(Rectangle())
            .overlay {
                Capsule()
                    .fill(LuttyTheme.primary.opacity(handleState.isDragging ? 1.0 : handleState.isHovered ? 0.85 : 0.0))
                    .frame(width: 2.5, height: max(8, height - 8))
            }
            .onHover { inside in
                handleState.isHovered = inside
                handleState.setCursorPushed(inside)
            }
            .onDisappear {
                handleState.isHovered = false
                handleState.setCursorPushed(false)
                if handleState.isDragging {
                    handleState.isDragging = false
                    state.activeSnapGuide = nil
                    state.activeTrimTooltip = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        handleState.isDragging = true
                        guard pixelsPerSecond > 0 else { return }
                        let rawDelta = Double(value.translation.width) / pixelsPerSecond
                        let snappedDelta = resolvedDelta(rawDelta: rawDelta, updateGuide: true)
                        let newLength = max(0.1, itemRange.duration + (edge == .leading ? -snappedDelta : snappedDelta))
                        let newEdgeTime = max(0, (edge == .leading ? itemRange.start : itemRange.end) + snappedDelta)
                        state.activeTrimTooltip = SingleClipShotNaming.trimTooltip(
                            title: itemTitle,
                            edgeTime: newEdgeTime,
                            deltaSeconds: snappedDelta,
                            newDuration: newLength,
                            isFreeze: isFreeze
                        )
                    }
                    .onEnded { value in
                        handleState.isDragging = false
                        state.activeSnapGuide = nil
                        state.activeTrimTooltip = nil
                        guard pixelsPerSecond > 0 else { return }
                        let rawDelta = Double(value.translation.width) / pixelsPerSecond
                        let delta = resolvedDelta(rawDelta: rawDelta, updateGuide: false)
                        if delta.isFinite, abs(delta) > 1e-4 {
                            onCommitDelta(delta)
                        }
                    }
            )
            .accessibilityLabel(edge == .leading ? "Trim start of \(itemTitle)" : "Trim end of \(itemTitle)")
            .help(edge == .leading ? "Drag to trim \(itemTitle) start." : "Drag to trim \(itemTitle) end.")
    }

    private func resolvedDelta(rawDelta: Double, updateGuide: Bool) -> Double {
        let baseEdge = edge == .leading ? itemRange.start : itemRange.end
        if edge == .leading && baseEdge <= 1e-4 && rawDelta < 0 {
            // Allow dragging left past 0.0 s to untrim a ripple-trimmed clip head.
            if updateGuide {
                state.activeSnapGuide = nil
            }
            return rawDelta
        }
        let proposed = min(max(0, baseEdge + rawDelta), max(duration, baseEdge + rawDelta))
        let snap = NLETimelineGeometry.snap(
            time: proposed,
            targets: snapTargets,
            pixelsPerSecond: pixelsPerSecond,
            enabled: snappingEnabled,
            excludingKinds: []
        )
        if updateGuide {
            state.activeSnapGuide = snap
        }
        return (snap?.snappedTime ?? proposed) - baseEdge
    }
}

// MARK: - NLETransitionJoinView

/// Interactive transition bowtie/bridge or healable cut join (`UX-080`, `UX-081`, `UX-090`).
struct NLETransitionJoinView: View {
    let join: NLETransitionItem
    let pixelsPerSecond: Double
    let laneHeight: CGFloat
    var hitHeight: CGFloat? = nil
    var compact: Bool = false
    let canEdit: Bool
    var canRemoveCut: Bool = false
    let isSelected: Bool
    let onSelect: () -> Void
    let onResize: (Double) -> Void
    var onRemoveCut: (() -> Void)? = nil

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var joinState = JoinState()

    @MainActor
    private final class JoinState: ObservableObject {
        @Published var isHovered = false
        var dragStartDuration: Double?
        private var cursorPushed = false

        func setCursorPushed(_ pushed: Bool) {
            if pushed && !cursorPushed {
                NSCursor.resizeLeftRight.push()
                cursorPushed = true
            } else if !pushed && cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
    }

    private var effectiveHitHeight: CGFloat {
        min(laneHeight, max(8, hitHeight ?? laneHeight))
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
        .onHover { inside in
            if canEdit || canRemoveCut || !isCut {
                joinState.isHovered = inside
            }
        }
        .onDisappear {
            joinState.isHovered = false
            joinState.setCursorPushed(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isCut ? "Cut" : "\(join.kindTitle) transition")
        .accessibilityValue(join.duration > 0 ? NLETimelineView.formatDurationShort(join.duration) : "Cut at \(NLETimelineView.formatTimecode(join.joinTime))")
        .accessibilityHint(
            canEdit
                ? "Click to edit transition or drag edge to resize duration."
                : (canRemoveCut ? "Click to select cut, or right-click to remove cut." : "Shot cut point.")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .help(join.duration > 0
              ? "\(join.kindTitle) (\(NLETimelineView.formatDurationShort(join.duration)))"
              : (canRemoveCut ? "Cut — click to select, drag adjacent edge to roll, or right-click to Remove Cut." : join.kindTitle))
    }

    @ViewBuilder
    private func cutJoinView(joinX: CGFloat) -> some View {
        if !canEdit && !canRemoveCut {
            Rectangle()
                .fill(LuttyTheme.primary.opacity(0.45))
                .frame(width: 1, height: laneHeight)
                .offset(x: joinX - 0.5)
                .allowsHitTesting(false)
        } else {
            let hovered = joinState.isHovered
            // UX-090: >= 8 pt invisible hit padding on each side while keeping the visual cut line 1 pt.
            let hitWidth: CGFloat = 16
            let lineColor = isSelected ? LuttyTheme.accent : LuttyTheme.primary.opacity(hovered ? 0.9 : 0.5)
            Button(action: onSelect) {
                ZStack {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: isSelected ? 2 : 1, height: effectiveHitHeight)
                    if hovered || isSelected {
                        Image(systemName: join.icon)
                            .font(LuttyTheme.captionFont.weight(.bold))
                            .foregroundStyle(LuttyTheme.primary)
                            .frame(width: 15, height: 15)
                            .background(LuttyTheme.raised.opacity(0.95), in: Circle())
                            .overlay {
                                Circle().strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.primary.opacity(0.6), lineWidth: 1)
                            }
                    }
                }
                .frame(width: hitWidth, height: effectiveHitHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .luttyContextMenu(isEnabled: canRemoveCut && onRemoveCut != nil) {
                guard let onRemoveCut, canRemoveCut else { return nil }
                let menu = LuttyNativeMenu.menu(title: "Cut")
                LuttyNativeMenu.addItem(to: menu, title: "Remove Cut", symbol: "scissors") {
                    onRemoveCut()
                }
                return menu
            }
            .offset(x: joinX - hitWidth * 0.5)
        }
    }

    private func durationJoinView(joinX: CGFloat, emphasise: Bool) -> some View {
        let hovered = joinState.isHovered
        let durationWidth = CGFloat(join.duration * pixelsPerSecond)
        let chipWidth: CGFloat = max(compact ? 22 : 28, durationWidth)
        let boundedHeight = effectiveHitHeight
        let chipHeight: CGFloat = compact ? min(20, max(8, boundedHeight - 4)) : min(26, max(10, boundedHeight - 8))
        let yOffset = max(1, (boundedHeight - chipHeight) * 0.35)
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
                        .font(LuttyTheme.captionFont.weight(.bold))
                        .foregroundStyle(LuttyTheme.primary)
                    if join.duration > 0, chipWidth >= 42 {
                        Text(NLETimelineView.formatDurationShort(join.duration))
                            .font(LuttyTheme.captionFont.weight(.semibold).monospaced())
                            .monospacedDigit()
                            .foregroundStyle(LuttyTheme.primary)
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
                        joinState.setCursorPushed(inside)
                    }
                    .onDisappear {
                        joinState.setCursorPushed(false)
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
            AnyShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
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

/// Scannable bottom strip of active-only effect pills on a video or audio bar (`UX-084`).
/// Never renders bare 3-letter codes (`STY`, `ADJ`, `MSK`): shows icon + readable label, or groups
/// by category with counts (`"Styles 2 · Mask · Crop"`) when tight. Plain click jumps to the owning
/// inspector section; right-click offers **Bypass** / **Enable**; `⌥`-click remains an accelerator.
struct NLEEffectBadgeStrip: View {
    let badges: [NLEEffectBadge]
    let availableWidth: CGFloat
    var compact: Bool = false
    var canToggleBypass: Bool = true
    var preserveTimeBadges: Bool = false
    var styleIndices: [String: Int] = [:]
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
            if layout.useCategorySummary {
                Button {
                    popoverState.showingOverflowPopover.toggle()
                } label: {
                    Text(Self.categorySummaryText(for: badges))
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .frame(height: compact ? 13 : 16)
                        .background(LuttyTheme.raised.opacity(0.92), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show all \(badges.count) effects")
                .help("Show all \(badges.count) applied effects.")
                .popover(isPresented: $popoverState.showingOverflowPopover, arrowEdge: .bottom) {
                    NLEEffectOverflowPopover(
                        title: "Applied Effects (\(badges.count))",
                        badges: badges,
                        styleIndices: styleIndices,
                        canToggleBypass: canToggleBypass
                    ) { badge, optionHeld in
                        popoverState.showingOverflowPopover = false
                        onSelectBadge(badge, optionHeld)
                    }
                }
            } else {
                ForEach(layout.visible) { badge in
                    NLEEffectBadgePill(
                        badge: badge,
                        styleIndex: styleIndices[badge.id],
                        compact: compact,
                        emphasise: emphasise,
                        canToggleBypass: canToggleBypass,
                        onSelectBadge: onSelectBadge
                    )
                }
                if layout.overflowCount > 0 {
                    Button {
                        popoverState.showingOverflowPopover.toggle()
                    } label: {
                        Text("+\(layout.overflowCount)")
                            .font(LuttyTheme.captionFont.weight(.bold).monospaced())
                            .foregroundStyle(LuttyTheme.primary)
                            .padding(.horizontal, compact ? 3 : 4)
                            .frame(height: compact ? 13 : 16)
                            .background(LuttyTheme.raised.opacity(0.95), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                            .overlay {
                                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                    .strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show all \(badges.count) effects")
                    .help("Show all \(badges.count) applied effects.")
                    .popover(isPresented: $popoverState.showingOverflowPopover, arrowEdge: .bottom) {
                        NLEEffectOverflowPopover(
                            title: "Applied Effects (\(badges.count))",
                            badges: badges,
                            styleIndices: styleIndices,
                            canToggleBypass: canToggleBypass
                        ) { badge, optionHeld in
                            popoverState.showingOverflowPopover = false
                            onSelectBadge(badge, optionHeld)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: availableWidth, alignment: .leading)
        .clipped()
    }

    private struct LayoutResult {
        let visible: [NLEEffectBadge]
        let overflowCount: Int
        let useCategorySummary: Bool
    }

    private func visibleLayout() -> LayoutResult {
        guard !badges.isEmpty, availableWidth >= 20 else {
            return LayoutResult(visible: [], overflowCount: badges.count, useCategorySummary: !badges.isEmpty)
        }
        let estimatedPillWidth: CGFloat = compact ? 58 : 74
        let overflowReserve: CGFloat = compact ? 24 : 28
        let maxWithoutOverflow = max(1, Int(floor(availableWidth / estimatedPillWidth)))
        if badges.count <= maxWithoutOverflow {
            return LayoutResult(visible: badges, overflowCount: 0, useCategorySummary: false)
        }
        let maxWithOverflow = max(0, Int(floor((availableWidth - overflowReserve) / estimatedPillWidth)))
        if maxWithOverflow == 0 && !preserveTimeBadges {
            return LayoutResult(visible: [], overflowCount: 0, useCategorySummary: true)
        }
        let shownCount = max(preserveTimeBadges ? 1 : 0, min(badges.count, maxWithOverflow))
        return LayoutResult(
            visible: Array(badges.prefix(shownCount)),
            overflowCount: max(0, badges.count - shownCount),
            useCategorySummary: false
        )
    }

    static func categorySummaryText(for badges: [NLEEffectBadge]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for badge in badges {
            let group: String = switch badge.category {
            case .style: "Styles"
            case .colour: "Colour"
            case .retouch: "Retouch"
            case .mask: "Mask"
            case .depth: "Depth"
            case .framing: "Crop"
            case .stabilise: "Stabilise"
            case .retime: "Speed"
            case .audio: "Audio"
            case .motion: "Motion"
            case .transition: "Transition"
            }
            if counts[group] == nil { order.append(group) }
            counts[group, default: 0] += 1
        }
        return order.prefix(3).map { group in
            let count = counts[group] ?? 1
            return count > 1 ? "\(group) \(count)" : group
        }.joined(separator: " · ")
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
            return "\(badge.detail) — Click to open \(section); right-click or ⌥-click to \(toggleVerb)."
        }
        return "\(badge.detail) — Click to open \(section)."
    }

    static func sectionDisplayName(_ sectionID: String) -> String {
        switch sectionID {
        case "styles.layers": "Style Layers"
        case "styles.controls": "Adjustments"
        case "styles.source": "Source"
        case "picture.crop": "Crop & Framing"
        case "picture.geometry": "Crop & Framing"
        case "picture.perspective": "Perspective & Lens"
        case "picture.stabilisation": "Stabilisation"
        case "picture.retouch": "Retouch"
        case "picture.depth": "Depth Effects"
        case "timeline.retime": "Shot Speed"
        case "audio.track": "Audio Track"
        case "audio.level": "Loudness"
        case "audio.cleanup": "Audio Cleanup"
        case "audio.equalizer": "Audio Equaliser"
        case "audio.match": "Loudness"
        default: sectionID
        }
    }
}

/// Interactive effect badge pill with hover highlight and right-click Bypass/Open context menu (`UX-084`).
private struct NLEEffectBadgePill: View {
    let badge: NLEEffectBadge
    let styleIndex: Int?
    let compact: Bool
    let emphasise: Bool
    let canToggleBypass: Bool
    let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    @StateObject private var hover = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    var body: some View {
        let color = NLEEffectBadgeStrip.color(for: badge.category)
        let title = styleIndex.map { "\($0) \(badge.label)" } ?? badge.label
        let tooltip = NLEEffectBadgeStrip.tooltip(for: badge, canToggleBypass: canToggleBypass)
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)

        Button {
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            onSelectBadge(badge, optionHeld)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: NLEEffectBadgeStrip.symbol(for: badge.category))
                    .font(LuttyTheme.captionFont.weight(.bold))
                Text(title)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .strikethrough(badge.isBypassed, color: LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .foregroundStyle(badge.isBypassed ? LuttyTheme.secondary : LuttyTheme.primary)
            .padding(.horizontal, compact ? 4 : 5)
            .frame(height: compact ? 13 : 16)
            .background {
                shape.fill(color.opacity(badge.isBypassed ? 0.16 : (hover.isHovered ? 0.88 : 0.72)))
            }
            .overlay {
                if badge.isBypassed {
                    shape.strokeBorder(
                        color.opacity(emphasise || hover.isHovered ? 0.95 : 0.65),
                        style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])
                    )
                } else if hover.isHovered || emphasise {
                    shape.strokeBorder(LuttyTheme.primary.opacity(0.95), lineWidth: 1)
                } else {
                    shape.strokeBorder(color.opacity(0.95), lineWidth: 0.75)
                }
            }
            .opacity(badge.isBypassed ? 0.65 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hover.isHovered != hovering { hover.isHovered = hovering }
        }
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: badge.label)
            let section = NLEEffectBadgeStrip.sectionDisplayName(badge.targetInspectorSection)
            LuttyNativeMenu.addItem(to: menu, title: "Open \(section)") {
                onSelectBadge(badge, false)
            }
            if badge.canToggleBypass && canToggleBypass {
                LuttyNativeMenu.addSeparator(to: menu)
                LuttyNativeMenu.addItem(to: menu, title: badge.isBypassed ? "Enable \(badge.label)" : "Bypass \(badge.label)") {
                    onSelectBadge(badge, true)
                }
            }
            return menu
        }
        .accessibilityLabel("\(badge.label), \(badge.category.rawValue) effect")
        .accessibilityValue(badge.isBypassed ? "Bypassed" : badge.detail)
        .accessibilityHint(
            badge.canToggleBypass && canToggleBypass
                ? "Click to open inspector. Right-click or Option-click to toggle bypass."
                : "Click to open inspector."
        )
        .help(tooltip)
    }
}

/// Shared overflow popover listing all applied effects with Open & Bypass actions (`UX-084`).
private struct NLEEffectOverflowPopover: View {
    let title: String
    let badges: [NLEEffectBadge]
    let styleIndices: [String: Int]
    let canToggleBypass: Bool
    let onSelectBadge: (NLEEffectBadge, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(LuttyTheme.bodyFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(badges) { badge in
                    let displayLabel = styleIndices[badge.id].map { "\($0) · \(badge.label)" } ?? badge.label
                    HStack(spacing: 8) {
                        Button {
                            let optionHeld = NSEvent.modifierFlags.contains(.option)
                            onSelectBadge(badge, optionHeld)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(NLEEffectBadgeStrip.color(for: badge.category))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(displayLabel)
                                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                                        .strikethrough(badge.isBypassed)
                                        .foregroundStyle(badge.isBypassed ? LuttyTheme.secondary : LuttyTheme.primary)
                                    Text(badge.detail)
                                        .font(LuttyTheme.captionFont)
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
}

// MARK: - NLEOverlayLaneView

/// Conditional overlay lane rendering overlapping Text overlay sub-rows with drag-to-move and edge-to-retime
/// (`UX-091`), chapter cards, moment marks, and focus keyframes.
struct NLEOverlayLaneView: View {
    let items: [NLEOverlayItem]
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    var compact: Bool = false
    var snapTargets: [NLESnapTarget] = []
    var snappingEnabled: Bool = true
    var state: NLETimelineViewState? = nil
    let onSelectItem: (String) -> Void
    var onMoveOverlay: ((String, Double) -> Void)? = nil
    var onTrimOverlay: ((String, NLETrimEdge, Double) -> Void)? = nil
    var itemContextMenu: ((NLEOverlayItem) -> AnyView)? = nil
    var itemNativeMenu: (@MainActor (NLEOverlayItem) -> NSMenu?)? = nil

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var drag = OverlayDragState()

    @MainActor
    private final class OverlayDragState: ObservableObject {
        @Published var activeID: String?
        @Published var mode: Mode = .none
        @Published var previewDeltaSeconds: Double = 0

        enum Mode: Equatable {
            case none, move, trimLeading, trimTrailing
        }
    }

    var body: some View {
        let scale = Double(max(1, displayScale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let keyframeItems = items.filter { $0.category == .focusKeyframe }
        let spanItems = items.filter { $0.category != .focusKeyframe }
        let rowLayout = NLEOverlayLaneLayout.assignRows(items: spanItems, maxRows: 2)
        let rowCount = max(1, rowLayout.rowCount)
        let rowHeight = max(8, (height - CGFloat(rowCount + 1)) / CGFloat(rowCount))

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.45))
                .frame(width: contentWidth, height: height)

            ForEach(keyframeItems) { item in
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
                                .stroke(item.isSelected ? LuttyTheme.accent : LuttyTheme.canvas.opacity(0.75), lineWidth: 1)
                        }
                        .frame(width: size, height: size)
                }
                .buttonStyle(.plain)
                .offset(x: min(max(0, contentWidth - size), max(0, cx - size * 0.5)), y: (height - size) * 0.5)
                .accessibilityLabel(item.title)
                .help(item.detail.map { "\(item.title) (\($0))" } ?? item.title)
            }

            ForEach(rowLayout.placements) { placement in
                let item = placement.item
                let range = displayedRange(for: item)
                let rect = NLETimelineGeometry.rect(
                    for: range,
                    pixelsPerSecond: pixelsPerSecond,
                    height: Double(rowHeight),
                    displayScale: scale
                )
                let itemW = max(12, rect.width)
                let tint = overlayTint(for: item.category)
                let yPos = 1 + CGFloat(placement.row) * (rowHeight + 1)
                let canDrag = item.category == .textOverlay && onMoveOverlay != nil
                let canTrim = item.category == .textOverlay && onTrimOverlay != nil && itemW >= 24

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(tint.opacity(item.isEnabled ? (item.isSelected ? 0.72 : 0.42) : 0.16))
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(
                            item.isSelected ? LuttyTheme.accent : (emphasise ? LuttyTheme.primary : tint.opacity(0.85)),
                            style: StrokeStyle(
                                lineWidth: item.isSelected ? 1.5 : 0.9,
                                dash: item.isEnabled ? [] : [2.5, 2]
                            )
                        )
                    if itemW >= 26 {
                        Text(item.title)
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(item.isEnabled ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, canTrim ? 7 : 4)
                    }

                    // Leading & trailing edge retime handles (`UX-091`)
                    if canTrim {
                        HStack(spacing: 0) {
                            overlayEdgeHandle(item: item, edge: .leading, height: rowHeight)
                            Spacer(minLength: 0)
                            overlayEdgeHandle(item: item, edge: .trailing, height: rowHeight)
                        }
                    }
                }
                .frame(width: itemW, height: rowHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                    onSelectItem(item.id)
                }
                .gesture(
                    DragGesture(minimumDistance: 3)
                        .onChanged { value in
                            guard canDrag, pixelsPerSecond > 0 else { return }
                            drag.activeID = item.id
                            drag.mode = .move
                            let raw = Double(value.translation.width) / pixelsPerSecond
                            drag.previewDeltaSeconds = snappedOverlayDelta(
                                baseTime: item.timeRange.start,
                                rawDelta: raw,
                                updateGuide: true
                            )
                        }
                        .onEnded { value in
                            guard canDrag, pixelsPerSecond > 0 else { return }
                            let raw = Double(value.translation.width) / pixelsPerSecond
                            let delta = snappedOverlayDelta(
                                baseTime: item.timeRange.start,
                                rawDelta: raw,
                                updateGuide: false
                            )
                            drag.activeID = nil
                            drag.mode = .none
                            drag.previewDeltaSeconds = 0
                            state?.activeSnapGuide = nil
                            if abs(delta) > 1e-4 {
                                onMoveOverlay?(item.id, delta)
                            }
                        }
                )
                .nleContextMenu(
                    native: itemNativeMenu.map { build in { @MainActor in build(item) } },
                    fallback: itemContextMenu.map { build in { build(item) } }
                )
                .offset(x: rect.minX, y: yPos)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.title), \(item.category.rawValue)")
                .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityAction { onSelectItem(item.id) }
                .help(item.detail.map { "\(item.title) · \($0)" } ?? item.title)
            }

            // Overflow cluster badge when more than 2 text overlays overlap at the same time (`UX-091`)
            if !rowLayout.overflowItems.isEmpty {
                let first = rowLayout.overflowItems[0]
                let x = CGFloat(NLETimelineGeometry.x(
                    forTime: first.timeRange.start,
                    pixelsPerSecond: pixelsPerSecond,
                    displayScale: scale
                ))
                Menu {
                    ForEach(rowLayout.overflowItems) { extra in
                        Button(extra.title) { onSelectItem(extra.id) }
                    }
                } label: {
                    let total = rowLayout.overflowItems.count + 2
                    Text("\(total) titles here")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(LuttyTheme.raised.opacity(0.95), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(LuttyTheme.accent.opacity(0.7), lineWidth: 1)
                        }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .offset(x: min(max(2, contentWidth - 88), max(2, x)), y: max(0, height - 15))
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
    }

    private func overlayEdgeHandle(item: NLEOverlayItem, edge: NLETrimEdge, height: CGFloat) -> some View {
        Color.clear
            .frame(width: 6, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        guard pixelsPerSecond > 0 else { return }
                        drag.activeID = item.id
                        drag.mode = (edge == .leading) ? .trimLeading : .trimTrailing
                        let raw = Double(value.translation.width) / pixelsPerSecond
                        let base = (edge == .leading) ? item.timeRange.start : item.timeRange.end
                        drag.previewDeltaSeconds = snappedOverlayDelta(baseTime: base, rawDelta: raw, updateGuide: true)
                    }
                    .onEnded { value in
                        guard pixelsPerSecond > 0 else { return }
                        let raw = Double(value.translation.width) / pixelsPerSecond
                        let base = (edge == .leading) ? item.timeRange.start : item.timeRange.end
                        let delta = snappedOverlayDelta(baseTime: base, rawDelta: raw, updateGuide: false)
                        drag.activeID = nil
                        drag.mode = .none
                        drag.previewDeltaSeconds = 0
                        state?.activeSnapGuide = nil
                        if abs(delta) > 1e-4 {
                            onTrimOverlay?(item.id, edge, delta)
                        }
                    }
            )
            .help(edge == .leading ? "Drag to change when '\(item.title)' starts." : "Drag to change when '\(item.title)' ends.")
    }

    private func displayedRange(for item: NLEOverlayItem) -> NLETimeRange {
        guard drag.activeID == item.id else { return item.timeRange }
        let delta = drag.previewDeltaSeconds
        switch drag.mode {
        case .none:
            return item.timeRange
        case .move:
            let span = max(0.2, item.timeRange.duration)
            let start = min(max(0, duration - span), max(0, item.timeRange.start + delta))
            return NLETimeRange(start: start, end: min(duration, start + span))
        case .trimLeading:
            let start = min(item.timeRange.end - 0.2, max(0, item.timeRange.start + delta))
            return NLETimeRange(start: start, end: item.timeRange.end)
        case .trimTrailing:
            let end = max(item.timeRange.start + 0.2, min(duration, item.timeRange.end + delta))
            return NLETimeRange(start: item.timeRange.start, end: end)
        }
    }

    private func snappedOverlayDelta(baseTime: Double, rawDelta: Double, updateGuide: Bool) -> Double {
        let proposed = min(max(0, baseTime + rawDelta), duration)
        let snap = NLETimelineGeometry.snap(
            time: proposed,
            targets: snapTargets,
            pixelsPerSecond: pixelsPerSecond,
            enabled: snappingEnabled,
            excludingKinds: []
        )
        if updateGuide {
            state?.activeSnapGuide = snap
        }
        return (snap?.snappedTime ?? proposed) - baseTime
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

/// Multi-channel log-scaled (`-48 dB` floor, `UX-076`) waveform lane with passive gain envelope curve
/// (hidden in compact mode per `UX-243`), `"Source"` caption tag, freeze `"Silent"` spans (`UX-086`),
/// right-click audio track menu (`UX-075`), active-only badges, and magnetic-snap scrubbing.
struct NLEAudioLaneView: View {
    let items: [NLEAudioItem]
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    var viewportWidth: CGFloat = 0
    let height: CGFloat
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let canScrub: Bool
    var compact: Bool = false
    var canToggleBypass: Bool = true
    var silentSpans: [NLETimeRange] = []
    var showsSourceTag: Bool = true
    var laneContextMenu: (() -> AnyView)? = nil
    var laneNativeMenu: (@MainActor () -> NSMenu?)? = nil
    @ObservedObject var state: NLETimelineViewState
    let interaction: NLETimelineActionHandler

    @Environment(\.displayScale) private var displayScale
    @StateObject private var scrubState = NLEScrubGestureState()
    @GestureState private var isDraggingScrub = false

    private var badgeStripHeight: CGFloat { compact ? 13 : 16 }

    var body: some View {
        let scale = Double(max(1, displayScale))
        let verticalInset: CGFloat = compact ? 2 : 3
        let drawHeight = max(8, height - verticalInset * 2)
        let effectiveViewport = viewportWidth > 0 ? viewportWidth : state.lastViewportWidth
        let window = state.visibleXWindow(
            contentWidth: contentWidth,
            viewportWidth: effectiveViewport,
            overscanPoints: 256
        )

        ZStack(alignment: .topLeading) {
            // 1. Waveform + gain envelope Canvas + scrub gesture
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(LuttyTheme.canvas.opacity(0.75))

                if items.isEmpty {
                    Text("No audio track")
                        .font(LuttyTheme.captionFont)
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
                        audioItemCanvas(
                            item: item,
                            itemMinX: rect.minX,
                            width: w,
                            windowStartX: window.startX,
                            windowEndX: window.startX + window.width,
                            height: drawHeight
                        )
                        .offset(x: rect.minX)
                    }
                }

                // UX-086: label freeze-frame audio spans as "Silent"
                ForEach(Array(silentSpans.enumerated()), id: \.offset) { _, span in
                    let rect = NLETimelineGeometry.rect(
                        for: span,
                        pixelsPerSecond: pixelsPerSecond,
                        height: Double(drawHeight),
                        displayScale: scale
                    )
                    let spanW = max(2, rect.width)
                    ZStack {
                        Rectangle().fill(LuttyTheme.canvas.opacity(0.78))
                        if spanW >= 32 {
                            Text("Silent")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: spanW, height: drawHeight)
                    .offset(x: rect.minX)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: contentWidth, height: drawHeight, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .contentShape(Rectangle())
            .nleContextMenu(native: laneNativeMenu, fallback: laneContextMenu)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDraggingScrub) { _, dragging, _ in
                        dragging = true
                    }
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
                        scrubState.lastTime = resolved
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
                        scrubState.lastTime = resolved
                        scrubState.isScrubbing = false
                        state.activeSnapGuide = nil
                        interaction.scrub(to: resolved, phase: .ended)
                    }
            )
            .onChange(of: isDraggingScrub) { wasDragging, nowDragging in
                if wasDragging && !nowDragging && scrubState.isScrubbing {
                    scrubState.isScrubbing = false
                    state.activeSnapGuide = nil
                    interaction.scrub(to: scrubState.lastTime, phase: .ended)
                }
            }
            .onDisappear {
                if scrubState.isScrubbing {
                    scrubState.isScrubbing = false
                    state.activeSnapGuide = nil
                    interaction.scrub(to: scrubState.lastTime, phase: .ended)
                }
            }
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
        .accessibilityHint("Source waveform: the original recording, before Gain, Normalise and Cleanup.")
        .help("Click or drag to scrub the edited timeline. Right-click for audio track options.")
    }

    @ViewBuilder
    private func audioItemCanvas(
        item: NLEAudioItem,
        itemMinX: CGFloat,
        width: CGFloat,
        windowStartX: CGFloat,
        windowEndX: CGFloat,
        height: CGFloat
    ) -> some View {
        let hasWaveform = !item.waveformSamples.isEmpty && !item.isRemoved
        let isStereo = hasWaveform && item.channelCount > 1 && !item.secondaryWaveformSamples.isEmpty
        let localStartX = max(0, windowStartX - itemMinX)
        let localEndX = min(width, windowEndX - itemMinX)
        let visibleWidth = min(3584, max(0, localEndX - localStartX))

        ZStack(alignment: .topLeading) {
            if hasWaveform {
                if visibleWidth > 0 {
                    Canvas { context, size in
                        if item.ducked {
                            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.orange.opacity(0.10)))
                        }
                        let leftMuted = item.isMuted || item.isLeftMuted
                        let rightMuted = item.isMuted || item.isRightMuted
                        if isStereo {
                            let half = (size.height - 1) * 0.5
                            drawChannel(
                                samples: item.waveformSamples,
                                in: CGRect(x: 0, y: 0, width: size.width, height: half),
                                totalWidth: width,
                                windowOffsetX: localStartX,
                                muted: leftMuted,
                                context: &context
                            )
                            drawChannel(
                                samples: item.secondaryWaveformSamples,
                                in: CGRect(x: 0, y: half + 1, width: size.width, height: half),
                                totalWidth: width,
                                windowOffsetX: localStartX,
                                muted: rightMuted,
                                context: &context
                            )
                        } else {
                            drawChannel(
                                samples: item.waveformSamples,
                                in: CGRect(origin: .zero, size: size),
                                totalWidth: width,
                                windowOffsetX: localStartX,
                                muted: item.isMuted || item.isLeftMuted || item.isRightMuted,
                                context: &context
                            )
                        }

                        // Fade-in & fade-out ramp wedges (translated into window coordinates)
                        let itemDuration = max(0.001, item.timeRange.duration)
                        if item.fadeIn > 0 {
                            let fw = min(width * 0.5, width * CGFloat(item.fadeIn / itemDuration))
                            if fw > localStartX {
                                var fade = Path()
                                fade.move(to: CGPoint(x: -localStartX, y: 0))
                                fade.addLine(to: CGPoint(x: fw - localStartX, y: 0))
                                fade.addLine(to: CGPoint(x: -localStartX, y: size.height))
                                fade.closeSubpath()
                                context.fill(fade, with: .color(LuttyTheme.canvas.opacity(0.55)))
                            }
                        }
                        if item.fadeOut > 0 {
                            let fw = min(width * 0.5, width * CGFloat(item.fadeOut / itemDuration))
                            if width - fw < localStartX + size.width {
                                var fade = Path()
                                fade.move(to: CGPoint(x: width - localStartX, y: 0))
                                fade.addLine(to: CGPoint(x: width - fw - localStartX, y: 0))
                                fade.addLine(to: CGPoint(x: width - localStartX, y: size.height))
                                fade.closeSubpath()
                                context.fill(fade, with: .color(LuttyTheme.canvas.opacity(0.55)))
                            }
                        }

                        // Passive gain envelope curve (shown in Standard mode only, UX-243)
                        if !compact, item.gainEnvelope.count >= 2 {
                            let hasVariation = item.gainEnvelope.contains { abs($0.gainLinear - 1.0) > 0.01 }
                            if hasVariation {
                                var envPath = Path()
                                for (index, pt) in item.gainEnvelope.enumerated() {
                                    let rel = (pt.time - item.timeRange.start) / itemDuration
                                    let x = CGFloat(min(1, max(0, rel))) * width - localStartX
                                    let norm = Self.normalizedGainHeight(gainLinear: pt.gainLinear)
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
                    .frame(width: visibleWidth, height: height)
                    .offset(x: localStartX)
                }

                // UX-075: accessible hover & VoiceOver regions on audio fade-in / fade-out wedges
                let fadeDuration = max(0.001, item.timeRange.duration)
                if item.fadeIn > 0 {
                    let fadeWidth = min(width * 0.5, max(10, width * CGFloat(item.fadeIn / fadeDuration)))
                    let durationText = NLETimelineView.formatDurationShort(item.fadeIn)
                    Color.clear
                        .frame(width: fadeWidth, height: height)
                        .contentShape(Rectangle())
                        .help("Fade In · \(durationText) — adjust in Audio › Loudness.")
                        .accessibilityElement()
                        .accessibilityLabel("Audio fade in")
                        .accessibilityValue(durationText)
                }
                if item.fadeOut > 0 {
                    let fadeWidth = min(width * 0.5, max(10, width * CGFloat(item.fadeOut / fadeDuration)))
                    let durationText = NLETimelineView.formatDurationShort(item.fadeOut)
                    Color.clear
                        .frame(width: fadeWidth, height: height)
                        .contentShape(Rectangle())
                        .offset(x: max(0, width - fadeWidth))
                        .help("Fade Out · \(durationText) — adjust in Audio › Loudness.")
                        .accessibilityElement()
                        .accessibilityLabel("Audio fade out")
                        .accessibilityValue(durationText)
                }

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

                // UX-076: subtle "Source" (and "Muted" when muted) caption tag at top-trailing edge
                if showsSourceTag && width >= 64 {
                    HStack(spacing: 4) {
                        if item.isMuted {
                            Text("Muted")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 0.5)
                                .background(LuttyTheme.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        }
                        AudioSourceWaveformTag()
                    }
                    .padding(.top, 2)
                    .padding(.trailing, 4)
                    .frame(width: width, height: height, alignment: .topTrailing)
                }
            } else {
                Text(item.isRemoved ? "Audio removed" : (item.statusMessage ?? "No audio track"))
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private static func normalizedGainHeight(gainLinear: Double) -> Double {
        guard gainLinear.isFinite, gainLinear > 1e-4 else { return 0.0 }
        let db = 20.0 * log10(gainLinear)
        if db <= 0 {
            return max(0.0, (db + 24.0) / 24.0) * 0.60
        }
        return 0.60 + min(1.0, db / 12.0) * 0.40
    }

    private func channelTag(_ label: String) -> some View {
        Text(label)
            .font(LuttyTheme.captionFont.weight(.semibold).monospaced())
            .foregroundStyle(LuttyTheme.primary.opacity(0.9))
            .padding(.horizontal, 2.5)
            .padding(.vertical, 0.5)
            .background(LuttyTheme.canvas.opacity(0.82), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
    }

    private func drawChannel(
        samples: [Float],
        in rect: CGRect,
        totalWidth: CGFloat,
        windowOffsetX: CGFloat,
        muted: Bool,
        context: inout GraphicsContext
    ) {
        guard !samples.isEmpty, totalWidth > 0, rect.width > 0, rect.height > 1 else { return }
        let centerY = rect.midY
        let stepX = totalWidth / CGFloat(samples.count)
        var baseline = Path()
        baseline.move(to: CGPoint(x: rect.minX, y: centerY))
        baseline.addLine(to: CGPoint(x: rect.maxX, y: centerY))
        context.stroke(baseline, with: .color(.secondary.opacity(0.28)), lineWidth: 1)

        var peaks = Path()
        let maxHalf = max(1, rect.height * 0.5 - 1)
        let firstIndex = max(0, Int(floor(windowOffsetX / stepX)) - 1)
        let lastIndex = min(samples.count - 1, Int(ceil((windowOffsetX + rect.width) / stepX)) + 1)
        if firstIndex <= lastIndex {
            for index in firstIndex...lastIndex {
                let sample = samples[index]
                guard sample > 0 else { continue }
                // UX-076: log-scaled -48 dB floor matching AudioVisualizerCanvas so dialogue reads clearly.
                let level = CGFloat(AudioVisualizerCanvas.display(sample))
                guard level > 0 else { continue }
                let x = rect.minX + (CGFloat(index) + 0.5) * stepX - windowOffsetX
                guard x >= rect.minX - 2, x <= rect.maxX + 2 else { continue }
                let halfH = level * maxHalf
                peaks.move(to: CGPoint(x: x, y: centerY - halfH))
                peaks.addLine(to: CGPoint(x: x, y: centerY + halfH))
            }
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
    var lastTime: Double = 0
}

private extension View {
    /// Attaches a native AppKit `NSMenu` context menu when `native` is provided (immune to 60 fps
    /// playhead redraws collapsing open submenus, `IDEAS #4`), falling back to SwiftUI `.contextMenu`
    /// only when a legacy `AnyView` builder is supplied.
    @MainActor
    @ViewBuilder
    func nleContextMenu(
        native: (@MainActor () -> NSMenu?)? = nil,
        fallback: (() -> AnyView)? = nil
    ) -> some View {
        if let native {
            self.luttyContextMenu(makeMenu: native)
        } else if let fallback {
            self.contextMenu {
                fallback()
            }
        } else {
            self
        }
    }
}
