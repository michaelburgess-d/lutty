import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

// MARK: - NLEOverlayLaneView

/// Conditional overlay lane rendering overlapping Text overlay sub-rows with drag-to-move and edge-to-retime
/// (`UX-091`), chapter cards, moment marks, and focus keyframes.
package struct NLEOverlayLaneView: View {
    package let items: [NLEOverlayItem]
    package let duration: Double
    package let pixelsPerSecond: Double
    package let contentWidth: CGFloat
    package let height: CGFloat
    package var compact: Bool = false
    package var snapTargets: [NLESnapTarget] = []
    package var snappingEnabled: Bool = true
    package var state: NLETimelineViewState? = nil
    package let onSelectItem: (String) -> Void
    package var onMoveOverlay: ((String, Double) -> Void)? = nil
    package var onTrimOverlay: ((String, NLETrimEdge, Double) -> Void)? = nil
    package var onMoveKeyframe: ((NLEOverlayItem, Double) -> Void)? = nil
    package var itemNativeMenu: (@MainActor (NLEOverlayItem) -> NSMenu?)? = nil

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
            case none, move, trimLeading, trimTrailing, moveKeyframe
        }
    }

    package var body: some View {
        let scale = Double(max(1, displayScale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let keyframeItems = items.filter { $0.category == .focusKeyframe || $0.category == .motionKeyframe }
        let spanItems = items.filter { $0.category != .focusKeyframe && $0.category != .motionKeyframe }
        let rowLayout = NLEOverlayLaneLayout.assignRows(items: spanItems, maxRows: 2)
        let rowCount = max(1, rowLayout.rowCount)
        let rowHeight = max(8, (height - CGFloat(rowCount + 1)) / CGFloat(rowCount))

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.45))
                .frame(width: contentWidth, height: height)

            ForEach(rowLayout.placements) { placement in
                overlaySpanBar(
                    placement: placement,
                    rowHeight: rowHeight,
                    scale: scale,
                    emphasise: emphasise
                )
            }

            // Keyframe diamonds render above FX span bars so they remain visible and clickable.
            ForEach(keyframeItems) { item in
                keyframeMarker(item: item, scale: scale, emphasise: emphasise)
            }

            // Overflow cluster badge when more than 2 text overlays overlap at the same time (`UX-091`)
            if !rowLayout.overflowItems.isEmpty {
                overlayOverflowMenu(overflowItems: rowLayout.overflowItems, scale: scale)
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
    }

    private func keyframeMarker(item: NLEOverlayItem, scale: Double, emphasise: Bool) -> some View {
        let baseTime = item.anchorTime ?? item.timeRange.start
        let isDraggingThis = drag.activeID == item.id && drag.mode == .moveKeyframe
        let t = isDraggingThis ? min(max(0, baseTime + drag.previewDeltaSeconds), duration) : baseTime
        let cx = CGFloat(NLETimelineGeometry.x(forTime: t, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
        let diamondSize: CGFloat = compact ? 9 : 11
        let hitSize: CGFloat = max(diamondSize + 6, 15)
        let canDragKeyframe = item.category == .motionKeyframe && onMoveKeyframe != nil
        let fillTint: Color = if item.id.hasPrefix("vfxkf:") {
            LuttyTheme.warning
        } else {
            overlayTint(for: item.category)
        }
        let strokeColor: Color = (item.isSelected || isDraggingThis || emphasise)
            ? LuttyTheme.primary
            : LuttyTheme.canvas.opacity(0.85)
        let helpText: String = {
            let base = item.detail.map { "\(item.title) (\($0))" } ?? item.title
            let timeText = LuttyTimeFormat.tenths(t)
            return canDragKeyframe
                ? "\(base) at \(timeText) — Click to seek, drag to retime, right-click for easing or delete."
                : "\(base) at \(timeText)"
        }()

        return ZStack {
            NLEDiamondTransitionShape()
                .fill(fillTint)
                .overlay {
                    NLEDiamondTransitionShape()
                        .stroke(strokeColor, lineWidth: (item.isSelected || isDraggingThis) ? 1.5 : 1)
                }
                .frame(width: diamondSize, height: diamondSize)
        }
        .frame(width: hitSize, height: hitSize)
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectItem(item.id)
        }
        .gesture(keyframeMoveGesture(item: item, baseTime: baseTime, canDrag: canDragKeyframe))
        .nleContextMenu(
            native: itemNativeMenu.map { build in { @MainActor in build(item) } }
        )
        .offset(
            x: min(max(0, contentWidth - hitSize), max(0, cx - hitSize * 0.5)),
            y: (height - hitSize) * 0.5
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title) keyframe at \(LuttyTimeFormat.tenths(t))")
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onSelectItem(item.id) }
        .help(helpText)
    }

    private func keyframeMoveGesture(item: NLEOverlayItem, baseTime: Double, canDrag: Bool) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard canDrag, pixelsPerSecond > 0 else { return }
                drag.activeID = item.id
                drag.mode = .moveKeyframe
                let raw = Double(value.translation.width) / pixelsPerSecond
                drag.previewDeltaSeconds = snappedOverlayDelta(
                    baseTime: baseTime,
                    rawDelta: raw,
                    updateGuide: true
                )
            }
            .onEnded { value in
                guard canDrag, pixelsPerSecond > 0 else { return }
                let raw = Double(value.translation.width) / pixelsPerSecond
                let delta = snappedOverlayDelta(
                    baseTime: baseTime,
                    rawDelta: raw,
                    updateGuide: false
                )
                drag.activeID = nil
                drag.mode = .none
                drag.previewDeltaSeconds = 0
                state?.activeSnapGuide = nil
                if abs(delta) > 1e-4 {
                    let target = min(max(0, baseTime + delta), duration)
                    onMoveKeyframe?(item, target)
                }
            }
    }

    private func overlaySpanBar(
        placement: NLEOverlayLaneLayout.Placement,
        rowHeight: CGFloat,
        scale: Double,
        emphasise: Bool
    ) -> some View {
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
        let isEditableSpan = item.category == .textOverlay || item.category == .chapterCard || item.category == .fxSpan
        let canDrag = isEditableSpan && onMoveOverlay != nil
        let canTrim = isEditableSpan && onTrimOverlay != nil && itemW >= 24

        return ZStack(alignment: .leading) {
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
                HStack(spacing: 3) {
                    if item.category == .fxSpan && itemW >= 48 {
                        Image(systemName: "wand.and.stars")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(item.isEnabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    }
                    Text(item.title)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(item.isEnabled ? LuttyTheme.primary : LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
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
        .gesture(overlayMoveGesture(item: item, canDrag: canDrag))
        .nleContextMenu(
            native: itemNativeMenu.map { build in { @MainActor in build(item) } }
        )
        .offset(x: rect.minX, y: yPos)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(item.category.rawValue)")
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onSelectItem(item.id) }
        .help(item.detail.map { "\(item.title) · \($0)" } ?? item.title)
    }

    private func overlayMoveGesture(item: NLEOverlayItem, canDrag: Bool) -> some Gesture {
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
    }

    private func overlayOverflowMenu(overflowItems: [NLEOverlayItem], scale: Double) -> some View {
        let first = overflowItems[0]
        let x = CGFloat(NLETimelineGeometry.x(
            forTime: first.timeRange.start,
            pixelsPerSecond: pixelsPerSecond,
            displayScale: scale
        ))
        return Menu {
            ForEach(overflowItems) { extra in
                Button(extra.title) { onSelectItem(extra.id) }
            }
        } label: {
            let total = overflowItems.count + 2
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
        case .none, .moveKeyframe:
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
        NLETimelinePalette.overlayTint(for: category)
    }

    package init(
        items: [NLEOverlayItem],
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        height: CGFloat,
        compact: Bool = false,
        snapTargets: [NLESnapTarget] = [],
        snappingEnabled: Bool = true,
        state: NLETimelineViewState? = nil,
        onSelectItem: @escaping (String) -> Void,
        onMoveOverlay: ((String, Double) -> Void)? = nil,
        onTrimOverlay: ((String, NLETrimEdge, Double) -> Void)? = nil,
        onMoveKeyframe: ((NLEOverlayItem, Double) -> Void)? = nil,
        itemNativeMenu: (@MainActor (NLEOverlayItem) -> NSMenu?)? = nil
    ) {
        self.items = items
        self.duration = duration
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.height = height
        self.compact = compact
        self.snapTargets = snapTargets
        self.snappingEnabled = snappingEnabled
        self.state = state
        self.onSelectItem = onSelectItem
        self.onMoveOverlay = onMoveOverlay
        self.onTrimOverlay = onTrimOverlay
        self.onMoveKeyframe = onMoveKeyframe
        self.itemNativeMenu = itemNativeMenu
    }
}

// MARK: - NLEAudioLaneView

/// Multi-channel log-scaled (`-48 dB` floor, `UX-076`) waveform lane with passive gain envelope curve
/// (hidden in compact mode per `UX-243`), `"Source"` caption tag, freeze `"Silent"` spans (`UX-086`),
/// right-click audio track menu (`UX-075`), active-only badges, and magnetic-snap scrubbing.
package struct NLEAudioLaneView: View {
    package let items: [NLEAudioItem]
    package let duration: Double
    package let pixelsPerSecond: Double
    package let contentWidth: CGFloat
    package var viewportWidth: CGFloat = 0
    package let height: CGFloat
    package let snapTargets: [NLESnapTarget]
    package let snappingEnabled: Bool
    package let canScrub: Bool
    package var compact: Bool = false
    package var canToggleBypass: Bool = true
    package var silentSpans: [NLETimeRange] = []
    package var transitionJoins: [NLETransitionItem] = []
    package var onSelectAudioSplit: ((NLETransitionItem) -> Void)? = nil
    package var showsSourceTag: Bool = true
    package var laneNativeMenu: (@MainActor () -> NSMenu?)? = nil
    @ObservedObject package var state: NLETimelineViewState
    package let interaction: NLETimelineActionHandler

    @Environment(\.displayScale) private var displayScale
    @StateObject private var scrubState = NLEScrubGestureState()
    @GestureState private var isDraggingScrub = false

    private var badgeStripHeight: CGFloat { compact ? 13 : 16 }

    package var body: some View {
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
            audioWaveformTrackSurface(
                drawHeight: drawHeight,
                windowStartX: window.startX,
                windowEndX: window.startX + window.width,
                scale: scale
            )
            .offset(y: verticalInset)

            // 2. Clickable J/L audio split pills strictly ABOVE scrub gesture
            audioSplitBadgesOverlay(
                verticalInset: verticalInset,
                scale: scale
            )

            // 3. Active-only audio effect badges strictly ABOVE scrub gesture
            audioEffectBadgesOverlay(
                drawHeight: drawHeight,
                verticalInset: verticalInset,
                scale: scale
            )
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio waveform")
        .accessibilityHint("Source waveform: the original recording, before Gain, Normalise and Cleanup.")
        .help("Click or drag to move the playhead. Right-click for sound options. The waveform is the original recording, before Gain, Normalise and Cleanup.")
    }

    private func audioWaveformTrackSurface(
        drawHeight: CGFloat,
        windowStartX: CGFloat,
        windowEndX: CGFloat,
        scale: Double
    ) -> some View {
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
                        windowStartX: windowStartX,
                        windowEndX: windowEndX,
                        height: drawHeight
                    )
                    .offset(x: rect.minX)
                }
            }

            // UX-086: label freeze-frame audio spans as "Silent"
            ForEach(Array(silentSpans.enumerated()), id: \.offset) { _, span in
                silentSpanOverlay(span: span, drawHeight: drawHeight, scale: scale)
            }

            // Plan 110: J-Cut / L-Cut audio split overlap indicators
            ForEach(transitionJoins.filter { abs($0.audioSplitOffset) > 0.001 }) { join in
                audioSplitOverlay(join: join, drawHeight: drawHeight, scale: scale)
            }
        }
        .frame(width: contentWidth, height: drawHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        .contentShape(Rectangle())
        .nleContextMenu(native: laneNativeMenu)
        .gesture(audioScrubGesture)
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
    }

    private func silentSpanOverlay(span: NLETimeRange, drawHeight: CGFloat, scale: Double) -> some View {
        let rect = NLETimelineGeometry.rect(
            for: span,
            pixelsPerSecond: pixelsPerSecond,
            height: Double(drawHeight),
            displayScale: scale
        )
        let spanW = max(2, rect.width)
        return ZStack {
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

    private func audioSplitOverlay(join: NLETransitionItem, drawHeight: CGFloat, scale: Double) -> some View {
        let offset = join.audioSplitOffset
        let isJCut = offset < 0
        let start = max(0, min(join.joinTime, join.joinTime + offset))
        let end = min(duration, max(join.joinTime, join.joinTime + offset))
        let span = NLETimeRange(start: start, end: max(start, end))
        let rect = NLETimelineGeometry.rect(
            for: span,
            pixelsPerSecond: pixelsPerSecond,
            height: Double(drawHeight),
            displayScale: scale
        )
        let spanW = max(2, rect.width)
        let tint: Color = isJCut ? LuttyTheme.accent : LuttyTheme.warning
        return Rectangle()
            .fill(tint.opacity(0.22))
            .overlay(alignment: isJCut ? .leading : .trailing) {
                Rectangle()
                    .fill(tint)
                    .frame(width: 1.5)
            }
            .frame(width: spanW, height: drawHeight)
            .offset(x: rect.minX)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func audioSplitBadgesOverlay(
        verticalInset: CGFloat,
        scale: Double
    ) -> some View {
        let posix = Locale(identifier: "en_US_POSIX")
        ForEach(transitionJoins.filter { abs($0.audioSplitOffset) > 0.001 }) { join in
            let offset = join.audioSplitOffset
            let isJCut = offset < 0
            let formatted = String(format: "%+.1fs", locale: posix, offset)
            let pillText = isJCut ? "J \(formatted)" : "L \(formatted)"
            let tint: Color = isJCut ? LuttyTheme.accent : LuttyTheme.warning
            let joinX = CGFloat(NLETimelineGeometry.x(
                forTime: join.joinTime,
                pixelsPerSecond: pixelsPerSecond,
                displayScale: scale
            ))
            let estimatedPillWidth: CGFloat = 54
            let preferredX = isJCut ? (joinX - estimatedPillWidth - 2) : (joinX + 2)
            let clampedX = min(max(2, contentWidth - estimatedPillWidth - 2), max(2, preferredX))

            Button {
                if let onSelectAudioSplit {
                    onSelectAudioSplit(join)
                } else {
                    interaction.selectTransition(id: join.id)
                }
            } label: {
                Text(pillText)
                    .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(tint.opacity(join.isSelected ? 0.94 : 0.78), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                join.isSelected ? LuttyTheme.primary : tint,
                                lineWidth: join.isSelected ? 1.25 : 0.75
                            )
                    }
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .offset(x: clampedX, y: verticalInset + 2)
            .accessibilityLabel(isJCut ? "J-Cut \(formatted)" : "L-Cut \(formatted)")
            .accessibilityHint("Click to edit J/L audio split and crossfade.")
            .optionTooltip(
                isJCut ? "J-Cut \(formatted)" : "L-Cut \(formatted)",
                detail: isJCut
                    ? "The next shot’s sound starts before its picture. Click to adjust."
                    : "This shot’s sound carries on under the next picture. Click to adjust."
            )
        }
    }

    private var audioScrubGesture: some Gesture {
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
    }

    @ViewBuilder
    private func audioEffectBadgesOverlay(
        drawHeight: CGFloat,
        verticalInset: CGFloat,
        scale: Double
    ) -> some View {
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
                        canToggleBypass: canToggleBypass,
                        preferCategorySummary: true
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
                    audioWaveformDrawingCanvas(
                        item: item,
                        isStereo: isStereo,
                        width: width,
                        localStartX: localStartX,
                        visibleWidth: visibleWidth,
                        height: height
                    )
                }

                audioFadeAccessibilityOverlays(item: item, width: width, height: height)
                audioChannelLabelsOverlay(isStereo: isStereo, width: width, height: height)
                audioSourceTagOverlay(item: item, width: width, height: height)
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

    private func audioWaveformDrawingCanvas(
        item: NLEAudioItem,
        isStereo: Bool,
        width: CGFloat,
        localStartX: CGFloat,
        visibleWidth: CGFloat,
        height: CGFloat
    ) -> some View {
        Canvas { context, size in
            if item.ducked {
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(LuttyTheme.warning.opacity(0.10)))
            }
            drawWaveformChannels(
                item: item,
                isStereo: isStereo,
                size: size,
                totalWidth: width,
                localStartX: localStartX,
                context: &context
            )
            drawFadeWedges(
                item: item,
                size: size,
                totalWidth: width,
                localStartX: localStartX,
                context: &context
            )
            drawGainEnvelope(
                item: item,
                size: size,
                totalWidth: width,
                localStartX: localStartX,
                context: &context
            )
        }
        .frame(width: visibleWidth, height: height)
        .offset(x: localStartX)
    }

    @ViewBuilder
    private func audioFadeAccessibilityOverlays(
        item: NLEAudioItem,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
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
    }

    @ViewBuilder
    private func audioChannelLabelsOverlay(
        isStereo: Bool,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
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
    }

    @ViewBuilder
    private func audioSourceTagOverlay(
        item: NLEAudioItem,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        // UX-076: subtle "Source" (and "Muted" when muted) caption tag at top-trailing edge
        if (showsSourceTag || item.isMuted) && width >= 64 {
            HStack(spacing: 4) {
                if item.isMuted {
                    Text("Muted")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(LuttyTheme.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
                if showsSourceTag { AudioSourceWaveformTag() }
            }
            .padding(.top, 2)
            .padding(.trailing, 4)
            .frame(width: width, height: height, alignment: .topTrailing)
        }
    }

    private func drawWaveformChannels(
        item: NLEAudioItem,
        isStereo: Bool,
        size: CGSize,
        totalWidth: CGFloat,
        localStartX: CGFloat,
        context: inout GraphicsContext
    ) {
        let leftMuted = item.isMuted || item.isLeftMuted
        let rightMuted = item.isMuted || item.isRightMuted
        if isStereo {
            let half = (size.height - 1) * 0.5
            drawChannel(
                samples: item.waveformSamples,
                in: CGRect(x: 0, y: 0, width: size.width, height: half),
                totalWidth: totalWidth,
                windowOffsetX: localStartX,
                muted: leftMuted,
                context: &context
            )
            drawChannel(
                samples: item.secondaryWaveformSamples,
                in: CGRect(x: 0, y: half + 1, width: size.width, height: half),
                totalWidth: totalWidth,
                windowOffsetX: localStartX,
                muted: rightMuted,
                context: &context
            )
        } else {
            drawChannel(
                samples: item.waveformSamples,
                in: CGRect(origin: .zero, size: size),
                totalWidth: totalWidth,
                windowOffsetX: localStartX,
                muted: item.isMuted || item.isLeftMuted || item.isRightMuted,
                context: &context
            )
        }
    }

    private func drawFadeWedges(
        item: NLEAudioItem,
        size: CGSize,
        totalWidth: CGFloat,
        localStartX: CGFloat,
        context: inout GraphicsContext
    ) {
        let itemDuration = max(0.001, item.timeRange.duration)
        if item.fadeIn > 0 {
            let fw = min(totalWidth * 0.5, totalWidth * CGFloat(item.fadeIn / itemDuration))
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
            let fw = min(totalWidth * 0.5, totalWidth * CGFloat(item.fadeOut / itemDuration))
            if totalWidth - fw < localStartX + size.width {
                var fade = Path()
                fade.move(to: CGPoint(x: totalWidth - localStartX, y: 0))
                fade.addLine(to: CGPoint(x: totalWidth - fw - localStartX, y: 0))
                fade.addLine(to: CGPoint(x: totalWidth - localStartX, y: size.height))
                fade.closeSubpath()
                context.fill(fade, with: .color(LuttyTheme.canvas.opacity(0.55)))
            }
        }
    }

    private func drawGainEnvelope(
        item: NLEAudioItem,
        size: CGSize,
        totalWidth: CGFloat,
        localStartX: CGFloat,
        context: inout GraphicsContext
    ) {
        // Passive gain envelope curve (shown in Standard mode only, UX-243)
        guard !compact, item.gainEnvelope.count >= 2 else { return }
        let hasVariation = item.gainEnvelope.contains { abs($0.gainLinear - 1.0) > 0.01 }
        guard hasVariation else { return }
        let itemDuration = max(0.001, item.timeRange.duration)
        var envPath = Path()
        for (index, pt) in item.gainEnvelope.enumerated() {
            let rel = (pt.time - item.timeRange.start) / itemDuration
            let x = CGFloat(min(1, max(0, rel))) * totalWidth - localStartX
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
            with: .color(LuttyTheme.marker.opacity(item.isMuted ? 0.35 : 0.85)),
            lineWidth: 1.25
        )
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

    package init(
        items: [NLEAudioItem],
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat = 0,
        height: CGFloat,
        snapTargets: [NLESnapTarget],
        snappingEnabled: Bool,
        canScrub: Bool,
        compact: Bool = false,
        canToggleBypass: Bool = true,
        silentSpans: [NLETimeRange] = [],
        transitionJoins: [NLETransitionItem] = [],
        onSelectAudioSplit: ((NLETransitionItem) -> Void)? = nil,
        showsSourceTag: Bool = true,
        laneNativeMenu: (@MainActor () -> NSMenu?)? = nil,
        state: NLETimelineViewState,
        interaction: NLETimelineActionHandler
    ) {
        self.items = items
        self.duration = duration
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.viewportWidth = viewportWidth
        self.height = height
        self.snapTargets = snapTargets
        self.snappingEnabled = snappingEnabled
        self.canScrub = canScrub
        self.compact = compact
        self.canToggleBypass = canToggleBypass
        self.silentSpans = silentSpans
        self.transitionJoins = transitionJoins
        self.onSelectAudioSplit = onSelectAudioSplit
        self.showsSourceTag = showsSourceTag
        self.laneNativeMenu = laneNativeMenu
        self.state = state
        self.interaction = interaction
    }
}
