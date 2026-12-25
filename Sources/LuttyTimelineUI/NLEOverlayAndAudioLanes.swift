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
    /// How far one arrow key press moves a focused handle or keyframe.
    package var nudgeSeconds: Double = 1.0 / 30.0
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
    @GestureState private var isGestureDown = false

    @MainActor
    private final class OverlayDragState: ObservableObject {
        @Published var activeID: String?
        @Published var mode: Mode = .none
        @Published var previewDeltaSeconds: Double = 0
        /// A gesture is under way, even after Escape has put its item back.
        var isPressed = false
        var token: Int?
        var playhead: Double?

        enum Mode: Equatable {
            case none, move, trimLeading, trimTrailing, moveKeyframe
        }

        func reset() {
            activeID = nil
            mode = .none
            previewDeltaSeconds = 0
        }
    }

    /// What a gesture drags: its item, the times it starts from, and the limits of its movement.
    private struct DragSubject {
        let id: String
        let mode: OverlayDragState.Mode
        /// The time that snaps.
        let anchor: Double
        /// The item's own edges, which it never snaps to.
        let origins: [Double]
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
            // Identified by place in their track, so a keyframe keeps the keyboard focus as arrow keys move it.
            ForEach(Self.keyframeMarkers(keyframeItems)) { marker in
                keyframeMarker(marker, scale: scale, emphasise: emphasise)
            }

            // Overflow cluster badge when more than 2 text overlays overlap at the same time (`UX-091`)
            if !rowLayout.overflowItems.isEmpty {
                overlayOverflowMenu(overflowItems: rowLayout.overflowItems, scale: scale)
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .onChange(of: isGestureDown) { _, down in
            // Reached without `onEnded` when the gesture was taken away.
            if !down, drag.isPressed { endDrag(cancelling: true) }
        }
        .onDisappear {
            if drag.isPressed { endDrag(cancelling: true) }
        }
    }

    private struct KeyframeMarker: Identifiable {
        let id: String
        let item: NLEOverlayItem
        /// The keyframes on either side in the same track, which arrow keys stop short of.
        let previous: Double?
        let next: Double?
    }

    private static func keyframeMarkers(_ items: [NLEOverlayItem]) -> [KeyframeMarker] {
        func time(_ item: NLEOverlayItem) -> Double { item.anchorTime ?? item.timeRange.start }
        let tracks = Dictionary(grouping: items) { item in
            // An effect's keyframes name their effect, and a motion keyframe only its place and time.
            item.id.hasPrefix("vfxkf:") ? item.id.split(separator: ":").prefix(2).joined(separator: ":")
                : String(item.id.prefix { $0 != ":" })
        }
        return tracks.sorted { $0.key < $1.key }.flatMap { track, items in
            let ordered = items.sorted { time($0) < time($1) }
            return ordered.enumerated().map { index, item in
                KeyframeMarker(id: "\(track):\(index)", item: item,
                               previous: index > 0 ? time(ordered[index - 1]) : nil,
                               next: index + 1 < ordered.count ? time(ordered[index + 1]) : nil)
            }
        }
    }

    private func keyframeMarker(_ marker: KeyframeMarker, scale: Double, emphasise: Bool) -> some View {
        let item = marker.item
        let baseTime = item.anchorTime ?? item.timeRange.start
        let isDraggingThis = drag.activeID == item.id && drag.mode == .moveKeyframe
        let t = isDraggingThis ? min(max(0, baseTime + drag.previewDeltaSeconds), duration) : baseTime
        let cx = CGFloat(NLETimelineGeometry.x(forTime: t, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
        let diamondSize: CGFloat = compact ? 9 : 11
        let hitSize: CGFloat = 24
        let canDragKeyframe = item.category == .motionKeyframe && onMoveKeyframe != nil
        let fillTint: Color = if item.id.hasPrefix("vfxkf:") {
            LuttyTheme.warning
        } else {
            overlayTint(for: item.category)
        }
        let strokeColor: Color = (item.isSelected || isDraggingThis || emphasise)
            ? LuttyTheme.primary
            : LuttyTheme.canvas.opacity(0.85)
        let name = item.detail.map { "\(item.title) (\($0))" } ?? item.title

        return ZStack {
            NLEDiamondTransitionShape()
                .fill(fillTint)
                .overlay {
                    NLEDiamondTransitionShape()
                        .stroke(strokeColor, lineWidth: (item.isSelected || isDraggingThis) ? 1.5 : 1)
                }
                .frame(width: diamondSize, height: diamondSize)
        }
        .frame(width: hitSize, height: min(hitSize, height))
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectItem(item.id)
        }
        .gesture(keyframeMoveGesture(item: item, baseTime: baseTime, canDrag: canDragKeyframe))
        .nleContextMenu(
            native: itemNativeMenu.map { build in { @MainActor in build(item) } }
        )
        .modifier(MovableItem(isMovable: canDragKeyframe, name: "\(item.title) keyframe",
                              value: SingleClipShotNaming.formatSeconds(baseTime), nudge: nudgeSeconds,
                              onEditingChanged: { state?.drag.stepsEditing($0) }) { change in
            nudgeKeyframe(marker, by: change)
        })
        .offset(
            x: min(max(0, contentWidth - hitSize), max(0, cx - hitSize * 0.5)),
            y: max(0, height - hitSize) * 0.5
        )
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onSelectItem(item.id) }
        .optionTooltip("\(name) at \(LuttyTimeFormat.tenths(t))", detail: canDragKeyframe
            ? "Click to go there. Drag or press the arrow keys to move it. Right-click for easing or delete."
            : "Click to go there.")
    }

    /// Titles, effects, and their keyframes move with the arrow keys and VoiceOver steps. Focus keyframes and moments
    /// only show where something is.
    private struct MovableItem: ViewModifier {
        let isMovable: Bool
        let name: String
        let value: String
        let nudge: Double
        var focusable = true
        var focusRadius: CGFloat = 12
        let onEditingChanged: (Bool) -> Void
        let onStep: (Double) -> Void

        func body(content: Content) -> some View {
            if isMovable {
                content.luttyDragHandle(name: name, value: value, step: nudge, focusable: focusable,
                                        focusRadius: focusRadius,
                                        onEditingChanged: onEditingChanged, onStep: onStep)
            } else {
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(name)
                    .accessibilityValue(value)
            }
        }
    }

    private func nudgeKeyframe(_ marker: KeyframeMarker, by change: Double) {
        let from = marker.item.anchorTime ?? marker.item.timeRange.start
        // Keyframes closer than the editing tolerance would be moved as one from then on.
        let gap = max(nudgeSeconds, 0.05)
        let lowest = min(from, marker.previous.map { $0 + gap } ?? 0)
        let highest = max(from, marker.next.map { $0 - gap } ?? duration)
        let target = min(highest, max(lowest, from + change))
        if abs(target - from) > 1e-4 { onMoveKeyframe?(marker.item, target) }
    }

    private func keyframeMoveGesture(item: NLEOverlayItem, baseTime: Double, canDrag: Bool) -> some Gesture {
        dragGesture(minimumDistance: 3, isEnabled: canDrag,
                    DragSubject(id: item.id, mode: .moveKeyframe, anchor: baseTime, origins: [baseTime])) { delta in
            onMoveKeyframe?(item, min(max(0, baseTime + delta), duration))
        }
    }

    /// Every drag in the lane: it follows the pointer with snapping, Escape puts it back, and letting go applies it.
    /// Measured in the window, because the item moves under the pointer.
    private func dragGesture(minimumDistance: CGFloat, isEnabled: Bool, _ subject: DragSubject,
                             apply: @escaping (Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance, coordinateSpace: .global)
            .updating($isGestureDown) { _, down, _ in down = true }
            .onChanged { value in
                guard isEnabled, pixelsPerSecond > 0 else { return }
                if !drag.isPressed {
                    drag.isPressed = true
                    drag.playhead = state?.drag.playhead()
                    drag.token = state?.drag.begin { [drag, state] in
                        drag.reset()
                        state?.activeSnapGuide = nil
                    }
                }
                guard isDragLive else { return }
                drag.activeID = subject.id
                drag.mode = subject.mode
                drag.previewDeltaSeconds = snappedDelta(subject, value: value, updateGuide: true)
            }
            .onEnded { value in
                guard isEnabled, drag.isPressed else { return }
                let delta = isDragLive && pixelsPerSecond > 0 ? snappedDelta(subject, value: value, updateGuide: false) : 0
                endDrag(cancelling: false)
                if abs(delta) > 1e-4 { apply(delta) }
            }
    }

    private var isDragLive: Bool { state.map { $0.drag.isLive(drag.token) } ?? true }

    private func endDrag(cancelling: Bool) {
        if isDragLive {
            if cancelling { state?.drag.cancel() } else { state?.drag.finish() }
            state?.activeSnapGuide = nil
        }
        drag.isPressed = false
        drag.token = nil
        drag.reset()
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
        // The handles grow inward, leaving the middle to click and drag. Sized from the bar at rest, so a handle can't
        // vanish from under the pointer as its bar shrinks.
        let handleWidth: CGFloat? = isEditableSpan && onTrimOverlay != nil
            ? NLETimelineGeometry.trimHandleWidth(itemWidth: item.timeRange.duration * pixelsPerSecond).map { CGFloat($0) }
            : nil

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
                .padding(.horizontal, handleWidth == nil ? 4 : 9)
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
        .modifier(MovableItem(
            isMovable: canDrag, name: "\(item.title), \(Self.spokenName(of: item.category))",
            value: "\(SingleClipShotNaming.formatSeconds(item.timeRange.start)) to "
                + SingleClipShotNaming.formatSeconds(item.timeRange.end),
            nudge: nudgeSeconds, focusable: item.isSelected, focusRadius: LuttyTheme.badgeCornerRadius,
            onEditingChanged: { state?.drag.stepsEditing($0) }
        ) { change in
            onMoveOverlay?(item.id, change)
        })
        .accessibilityAddTraits(item.isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onSelectItem(item.id) }
        .optionTooltip(item.title, detail: item.detail ?? (canDrag ? "Click to select. Drag or press the arrow keys to move it." : "Click to select."))
        // Leading & trailing edge retime handles (`UX-091`), beside the bar so each has its own name.
        .overlay {
            if let handleWidth {
                HStack(spacing: 0) {
                    overlayEdgeHandle(item: item, edge: .leading, width: handleWidth, height: rowHeight)
                    Spacer(minLength: 0)
                    overlayEdgeHandle(item: item, edge: .trailing, width: handleWidth, height: rowHeight)
                }
            }
        }
        .offset(x: rect.minX, y: yPos)
    }

    private static func spokenName(of category: NLEOverlayItem.Category) -> String {
        switch category {
        case .textOverlay: "title"
        case .moment: "moment"
        case .beat: "beat"
        case .chapterCard: "chapter card"
        case .fxSpan: "effect"
        case .focusKeyframe, .motionKeyframe: "keyframe"
        }
    }

    private func overlayMoveGesture(item: NLEOverlayItem, canDrag: Bool) -> some Gesture {
        dragGesture(minimumDistance: 3, isEnabled: canDrag,
                    DragSubject(id: item.id, mode: .move, anchor: item.timeRange.start,
                                origins: [item.timeRange.start, item.timeRange.end])) { delta in
            onMoveOverlay?(item.id, delta)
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

    private func overlayEdgeHandle(item: NLEOverlayItem, edge: NLETrimEdge, width: CGFloat, height: CGFloat) -> some View {
        let isStart = edge == .leading
        let time = isStart ? item.timeRange.start : item.timeRange.end
        return Color.clear
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .overlay(alignment: isStart ? .leading : .trailing) {
                Capsule()
                    .fill(LuttyTheme.primary.opacity(0.85))
                    .frame(width: 3, height: max(6, height - 8))
                    .padding(.horizontal, 2)
                    .opacity(item.isSelected ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .gesture(dragGesture(
                minimumDistance: 2, isEnabled: true,
                DragSubject(id: item.id, mode: isStart ? .trimLeading : .trimTrailing, anchor: time, origins: [time])
            ) { delta in
                onTrimOverlay?(item.id, edge, delta)
            })
            .luttyDragHandle(
                name: isStart ? "Start of \(item.title)" : "End of \(item.title)",
                value: SingleClipShotNaming.formatSeconds(time),
                step: nudgeSeconds,
                focusable: item.isSelected,
                onEditingChanged: { state?.drag.stepsEditing($0) },
                onStep: { change in
                    onTrimOverlay?(item.id, edge, change)
                }
            )
            .optionTooltip(isStart ? "Start of \(item.title)" : "End of \(item.title)",
                           detail: isStart ? "Drag to change when it starts." : "Drag to change when it ends.")
    }

    private func displayedRange(for item: NLEOverlayItem) -> NLETimeRange {
        guard drag.activeID == item.id else { return item.timeRange }
        let delta = drag.previewDeltaSeconds
        switch drag.mode {
        case .none, .moveKeyframe:
            return item.timeRange
        case .move:
            return item.timeRange.moved(by: delta, within: duration)
        case .trimLeading:
            return item.timeRange.trimmed(.leading, by: delta, within: duration)
        case .trimTrailing:
            return item.timeRange.trimmed(.trailing, by: delta, within: duration)
        }
    }

    private func snappedDelta(_ subject: DragSubject, value: DragGesture.Value, updateGuide: Bool) -> Double {
        let proposed = min(max(0, subject.anchor + Double(value.translation.width) / pixelsPerSecond), duration)
        let snap = NLETimelineGeometry.dragSnap(
            time: proposed, from: subject.origins, targets: snapTargets, playhead: drag.playhead,
            pixelsPerSecond: pixelsPerSecond, enabled: nleSnaps(snappingEnabled)
        )
        if updateGuide { state?.activeSnapGuide = snap }
        return (snap?.snappedTime ?? proposed) - subject.anchor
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
        nudgeSeconds: Double = 1.0 / 30.0,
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
        self.nudgeSeconds = nudgeSeconds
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
    package var onReturnFocusToTimeline: (() -> Void)? = nil
    package let state: NLETimelineViewState
    package let interaction: NLETimelineActionHandler

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @StateObject private var scrubState = NLEScrubGestureState()
    @StateObject private var volumeState = NLEAudioLaneVolumeState()
    @GestureState private var isDraggingScrub = false

    private var badgeStripHeight: CGFloat { compact ? 13 : 16 }

    /// Shot volume spans from the active single-clip audio item when audio is present and not removed.
    private var activeShotVolumeItem: NLEAudioItem? {
        items.first { !$0.isRemoved && $0.channelCount > 0 && !$0.shotVolumes.isEmpty }
    }

    private var shotVolumeSpans: [NLEShotVolumeSpan] {
        activeShotVolumeItem?.shotVolumes ?? []
    }

    package var body: some View {
        let scale = Double(max(1, displayScale))
        let emphasise = differentiateWithoutColor || contrast == .increased
        let verticalInset: CGFloat = compact ? 2 : 3
        let drawHeight = max(8, height - verticalInset * 2)
        let effectiveViewport = viewportWidth > 0 ? viewportWidth : state.lastViewportWidth
        let window = state.visibleXWindow(
            contentWidth: contentWidth,
            viewportWidth: effectiveViewport,
            overscanPoints: 256
        )
        let spans = shotVolumeSpans
        let spansMuted = activeShotVolumeItem?.isMuted ?? false

        ZStack(alignment: .topLeading) {
            // 1. Waveform + J/L tint + shot volume line Canvas + unified scrub / volume-drag gesture
            audioWaveformTrackSurface(
                drawHeight: drawHeight,
                windowStartX: window.startX,
                windowWidth: window.width,
                windowEndX: window.startX + window.width,
                effectiveViewport: effectiveViewport,
                scale: scale,
                emphasise: emphasise,
                shotSpans: spans,
                spansMuted: spansMuted
            )
            .offset(y: verticalInset)

            // The sound that a trim in progress would take away
            NLETrimDragOverlay(
                drag: state.drag, state: state, pixelsPerSecond: pixelsPerSecond, contentWidth: contentWidth,
                viewportWidth: viewportWidth, height: drawHeight, isShotLane: false
            )
            .offset(y: verticalInset)

            // 2. Per-shot keyboard focus ring and VoiceOver elements (never take clicks)
            if !spans.isEmpty {
                NLEShotVolumeAccessibleHandlesOverlay(
                    spans: spans,
                    compact: compact,
                    pixelsPerSecond: pixelsPerSecond,
                    drawHeight: drawHeight,
                    verticalInset: verticalInset,
                    displayScale: scale,
                    volumeState: volumeState,
                    interaction: interaction,
                    onReturnFocusToTimeline: onReturnFocusToTimeline
                )
            }

            // 3. Clickable J/L audio split pills strictly ABOVE scrub gesture and volume line
            audioSplitBadgesOverlay(
                verticalInset: verticalInset,
                scale: scale
            )

            // 4. Active-only audio effect badges strictly ABOVE scrub gesture and volume line
            audioEffectBadgesOverlay(
                drawHeight: drawHeight,
                verticalInset: verticalInset,
                scale: scale
            )

            // 5. Floating shot volume readout / typed entry outside the clipped track surface
            if !compact, !spans.isEmpty {
                NLEShotVolumeReadoutOverlay(
                    spans: spans,
                    pixelsPerSecond: pixelsPerSecond,
                    contentWidth: contentWidth,
                    viewportWidth: effectiveViewport,
                    scrollOffset: state.scrollOffset,
                    drawHeight: drawHeight,
                    verticalInset: verticalInset,
                    displayScale: scale,
                    volumeState: volumeState
                )
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .onChange(of: spans.map(\.shotID)) { _, ids in
            volumeState.pruneControllers(keeping: Set(ids))
        }
        .onChange(of: spans.filter(\.isEditable).map(\.shotID)) { _, editable in
            // The shot being dragged was deleted or made Silent: the rest of the drag does nothing.
            guard case .draggingVolume(let span, _, _) = volumeState.mode, !editable.contains(span.shotID) else { return }
            state.drag.finish()
            volumeState.cancelVolumeDrag()
            interaction.setShotVolume(shotID: span.shotID, gainDB: span.gainDB, phase: .ended)
        }
        .onChange(of: state.cutTool.isActive || compact || !spans.contains(where: \.isEditable)) { _, hidesLine in
            if hidesLine { volumeState.clearHover() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Audio waveform")
        .accessibilityHint("Source waveform: the original recording, before Shot Volume, Gain, Normalise and Cleanup.")
        .help("Click or drag to move the playhead. Right-click for sound options. The waveform is the original recording, before Shot Volume, Gain, Normalise and Cleanup.")
    }

    private func audioWaveformTrackSurface(
        drawHeight: CGFloat,
        windowStartX: CGFloat,
        windowWidth: CGFloat,
        windowEndX: CGFloat,
        effectiveViewport: CGFloat,
        scale: Double,
        emphasise: Bool,
        shotSpans: [NLEShotVolumeSpan],
        spansMuted: Bool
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

            // Plan 140 Stage 3: per-shot volume line and drag-only 0 dB guide above waveform and J/L tint
            if !compact, !shotSpans.isEmpty, windowWidth > 0 {
                NLEShotVolumeCanvas(
                    spans: shotSpans,
                    isMuted: spansMuted,
                    pixelsPerSecond: pixelsPerSecond,
                    contentWidth: contentWidth,
                    viewportWidth: effectiveViewport,
                    scrollOffset: state.scrollOffset,
                    windowStartX: windowStartX,
                    windowWidth: windowWidth,
                    drawHeight: drawHeight,
                    displayScale: scale,
                    emphasise: emphasise,
                    volumeState: volumeState
                )
            }

            // Above the line, but inside the surface, so hovering and clicking a tag still reach the lane.
            audioSourceTagsOverlay(drawHeight: drawHeight, scale: scale)
        }
        .frame(width: contentWidth, height: drawHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            handleTrackHover(phase: phase, drawHeight: drawHeight, shotSpans: shotSpans)
        }
        .nleContextMenu(native: laneNativeMenu)
        .gesture(audioTrackGesture(drawHeight: drawHeight, shotSpans: shotSpans))
        .onChange(of: isDraggingScrub) { wasDragging, nowDragging in
            guard wasDragging && !nowDragging else { return }
            // A gesture that ended by itself runs `onEnded`, perhaps after this. Only one taken away needs help.
            let step = volumeState.gestureStep
            DispatchQueue.main.async {
                if volumeState.gestureStep == step { handleGestureInterrupted() }
            }
        }
        .onDisappear {
            handleGestureInterrupted()
            volumeState.cleanupOnDisappear()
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

    private func handleTrackHover(
        phase: HoverPhase,
        drawHeight: CGFloat,
        shotSpans: [NLEShotVolumeSpan]
    ) {
        guard case .active(let location) = phase, !compact, shotSpans.contains(where: \.isEditable) else {
            // Also mid-drag, or the cursor would stay after a release outside the lane.
            volumeState.clearHover()
            return
        }
        // Keep the hovered shot frozen during a scrub, trim, cut-tool hold, or active press.
        guard !scrubState.isScrubbing, !state.drag.isActive, !state.cutTool.isActive,
              case .idle = volumeState.mode else {
            return
        }
        let hovered = NLEShotVolumeGeometry.hoveredSpan(
            atX: Double(location.x),
            in: shotSpans,
            pixelsPerSecond: pixelsPerSecond
        )
        let grabHit = NLEShotVolumeGeometry.hitTestSpan(
            at: location,
            in: shotSpans,
            pixelsPerSecond: pixelsPerSecond,
            drawHeight: Double(drawHeight)
        )
        if volumeState.hoveredSpanID != hovered?.shotID {
            volumeState.hoveredSpanID = hovered?.shotID
        }
        let inZone = grabHit != nil
        if volumeState.hoveredInGrabZone != inZone {
            volumeState.hoveredInGrabZone = inZone
        }
        volumeState.setCursorPushed(inZone)
        volumeState.updateHint(for: grabHit)
    }

    private func resolvedScrubTime(forX x: CGFloat, updateGuide: Bool) -> Double {
        let rawTime = NLETimelineGeometry.time(
            forX: Double(x),
            pixelsPerSecond: pixelsPerSecond,
            duration: duration
        )
        let snap = NLETimelineGeometry.snap(
            time: rawTime,
            targets: snapTargets,
            pixelsPerSecond: pixelsPerSecond,
            enabled: nleSnaps(snappingEnabled),
            excludingKinds: [.playhead]
        )
        if updateGuide { state.activeSnapGuide = snap }
        return snap?.snappedTime ?? rawTime
    }

    private func beginOrContinueScrub(atX x: CGFloat) {
        guard canScrub, duration > 0, pixelsPerSecond > 0 else { return }
        let resolved = resolvedScrubTime(forX: x, updateGuide: true)
        scrubState.lastTime = resolved
        if !scrubState.isScrubbing {
            scrubState.isScrubbing = true
            interaction.scrub(to: resolved, phase: .began)
        } else {
            interaction.scrub(to: resolved, phase: .changed)
        }
    }

    private func endScrub(atX x: CGFloat) {
        guard canScrub, duration > 0, pixelsPerSecond > 0 else { return }
        let resolved = resolvedScrubTime(forX: x, updateGuide: false)
        scrubState.lastTime = resolved
        scrubState.isScrubbing = false
        state.activeSnapGuide = nil
        interaction.scrub(to: resolved, phase: .ended)
    }

    private func handleGestureInterrupted() {
        if scrubState.isScrubbing {
            scrubState.isScrubbing = false
            state.activeSnapGuide = nil
            interaction.scrub(to: scrubState.lastTime, phase: .ended)
        }
        switch volumeState.mode {
        case .draggingVolume:
            if state.drag.isLive(volumeState.dragToken) {
                state.drag.cancel()
            }
            // The gesture won't end by itself, so be ready for the next press.
            volumeState.finishVolumeDrag()
        case .undecided, .doubleClickReset, .cancelled, .scrubbing:
            volumeState.clearPressUI()
            volumeState.mode = .idle
            if !volumeState.hoveredInGrabZone { volumeState.setCursorPushed(false) }
        case .idle:
            break
        }
    }

    private func audioTrackGesture(drawHeight: CGFloat, shotSpans: [NLEShotVolumeSpan]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isDraggingScrub) { _, dragging, _ in
                dragging = true
            }
            .onChanged { value in
                guard duration > 0, pixelsPerSecond > 0 else { return }
                let allowVolume = !compact && shotSpans.contains(where: \.isEditable)

                if case .idle = volumeState.mode {
                    volumeState.gestureStep += 1
                    let hitSpan = allowVolume
                        ? NLEShotVolumeGeometry.hitTestSpan(
                            at: value.startLocation,
                            in: shotSpans,
                            pixelsPerSecond: pixelsPerSecond,
                            drawHeight: Double(drawHeight)
                        )
                        : nil

                    if let hitSpan {
                        let isDoubleClick = volumeState.pressTracker.press(
                            x: Double(value.startLocation.x),
                            y: Double(value.startLocation.y),
                            time: value.time.timeIntervalSinceReferenceDate,
                            interval: NSEvent.doubleClickInterval
                        ) && volumeState.lastPressShotID == hitSpan.shotID

                        if isDoubleClick {
                            volumeState.closeKeyboardEdits()
                            volumeState.lastPressShotID = nil
                            volumeState.mode = .doubleClickReset
                            volumeState.activeSpanID = hitSpan.shotID
                            volumeState.liveGainDB = 0
                            volumeState.pointerX = value.location.x
                            volumeState.isDraggingVolume = false
                            volumeState.isCaughtAtZero = false
                            interaction.setShotVolume(shotID: hitSpan.shotID, gainDB: hitSpan.gainDB, phase: .began)
                            interaction.setShotVolume(shotID: hitSpan.shotID, gainDB: 0, phase: .changed)
                            interaction.setShotVolume(shotID: hitSpan.shotID, gainDB: 0, phase: .ended)
                            return
                        }

                        volumeState.lastPressShotID = hitSpan.shotID
                        volumeState.mode = .undecided(span: hitSpan, startPoint: value.startLocation)
                        volumeState.activeSpanID = hitSpan.shotID
                        volumeState.liveGainDB = hitSpan.gainDB
                        volumeState.pointerX = value.location.x
                        volumeState.isDraggingVolume = false
                        volumeState.isCaughtAtZero = false
                        volumeState.setCursorPushed(true)
                    } else {
                        volumeState.lastPressShotID = nil
                        volumeState.mode = .scrubbing
                        beginOrContinueScrub(atX: value.location.x)
                        return
                    }
                }

                switch volumeState.mode {
                case .idle, .doubleClickReset, .cancelled:
                    return
                case .scrubbing:
                    beginOrContinueScrub(atX: value.location.x)
                case .undecided(let span, _):
                    volumeState.pointerX = value.location.x
                    switch NLEShotVolumeGeometry.decideDrag(translation: value.translation) {
                    case .pending:
                        return
                    case .scrub:
                        volumeState.lastPressShotID = nil
                        volumeState.clearPressUI()
                        volumeState.setCursorPushed(false)
                        volumeState.mode = .scrubbing
                        beginOrContinueScrub(atX: value.location.x)
                    case .volume:
                        volumeState.lastPressShotID = nil
                        let originalDB = span.gainDB
                        let shotID = span.shotID
                        let session = NLEShotVolumeDragSession(
                            startGainDB: originalDB,
                            decisionY: Double(value.location.y),
                            drawHeight: Double(drawHeight)
                        )
                        volumeState.closeKeyboardEdits()
                        volumeState.dragToken = state.drag.begin { [volumeState, interaction] in
                            volumeState.cancelVolumeDrag()
                            interaction.setShotVolume(shotID: shotID, gainDB: originalDB, phase: .cancelled)
                        }
                        interaction.setShotVolume(shotID: shotID, gainDB: originalDB, phase: .began)
                        volumeState.mode = .draggingVolume(span: span, originalDB: originalDB, session: session)
                        volumeState.activeSpanID = shotID
                        volumeState.isDraggingVolume = true
                        volumeState.liveGainDB = originalDB
                        volumeState.isCaughtAtZero = false
                        volumeState.setCursorPushed(true)
                    }
                case .draggingVolume(let span, let originalDB, var session):
                    guard state.drag.isLive(volumeState.dragToken) else { return }
                    let modifiers = NSEvent.modifierFlags
                    let fine = !modifiers.isDisjoint(with: [.option, .shift])
                    let commandHeld = modifiers.contains(.command)
                    let update = session.update(
                        currentY: Double(value.location.y),
                        fine: fine,
                        commandHeld: commandHeld
                    )
                    volumeState.mode = .draggingVolume(span: span, originalDB: originalDB, session: session)
                    volumeState.pointerX = value.location.x
                    if volumeState.liveGainDB != update.gainDB {
                        volumeState.liveGainDB = update.gainDB
                    }
                    if volumeState.isCaughtAtZero != update.isCaughtAtZero {
                        volumeState.isCaughtAtZero = update.isCaughtAtZero
                    }
                    interaction.setShotVolume(shotID: span.shotID, gainDB: update.gainDB, phase: .changed)
                }
            }
            .onEnded { value in
                volumeState.gestureStep += 1
                switch volumeState.mode {
                case .idle:
                    return
                case .scrubbing:
                    volumeState.mode = .idle
                    endScrub(atX: value.location.x)
                case .undecided:
                    volumeState.clearPressUI()
                    volumeState.mode = .idle
                    if canScrub, duration > 0, pixelsPerSecond > 0 {
                        let resolved = resolvedScrubTime(forX: value.location.x, updateGuide: false)
                        scrubState.lastTime = resolved
                        scrubState.isScrubbing = false
                        state.activeSnapGuide = nil
                        interaction.scrub(to: resolved, phase: .began)
                        interaction.scrub(to: resolved, phase: .ended)
                    }
                    if !volumeState.hoveredInGrabZone { volumeState.setCursorPushed(false) }
                case .draggingVolume(let span, _, _):
                    if state.drag.isLive(volumeState.dragToken) {
                        let finalDB = volumeState.liveGainDB ?? span.gainDB
                        state.drag.finish()
                        volumeState.finishVolumeDrag()
                        interaction.setShotVolume(shotID: span.shotID, gainDB: finalDB, phase: .ended)
                    } else {
                        volumeState.finishVolumeDrag()
                    }
                case .doubleClickReset, .cancelled:
                    volumeState.clearPressUI()
                    volumeState.mode = .idle
                    if !volumeState.hoveredInGrabZone { volumeState.setCursorPushed(false) }
                }
            }
    }

    @ViewBuilder
    private func audioSourceTagsOverlay(
        drawHeight: CGFloat,
        scale: Double
    ) -> some View {
        ForEach(items) { item in
            let hasWaveform = !item.waveformSamples.isEmpty && !item.isRemoved
            if hasWaveform {
                let rect = NLETimelineGeometry.rect(
                    for: item.timeRange,
                    pixelsPerSecond: pixelsPerSecond,
                    height: Double(drawHeight),
                    displayScale: scale
                )
                let w = max(2, rect.width)
                audioSourceTagOverlay(item: item, width: w, height: drawHeight)
                    .offset(x: rect.minX)
            }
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
                .accessibilityElement()
                .accessibilityLabel("Audio fade in")
                .accessibilityValue(durationText)
                .optionTooltip("Fade In, \(durationText)", detail: "Change it in Audio › Loudness.")
        }
        if item.fadeOut > 0 {
            let fadeWidth = min(width * 0.5, max(10, width * CGFloat(item.fadeOut / fadeDuration)))
            let durationText = NLETimelineView.formatDurationShort(item.fadeOut)
            Color.clear
                .frame(width: fadeWidth, height: height)
                .contentShape(Rectangle())
                .offset(x: max(0, width - fadeWidth))
                .accessibilityElement()
                .accessibilityLabel("Audio fade out")
                .accessibilityValue(durationText)
                .optionTooltip("Fade Out, \(durationText)", detail: "Change it in Audio › Loudness.")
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
            let norm = NLEShotVolumeGeometry.normalizedGainHeight(gainLinear: pt.gainLinear)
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
        onReturnFocusToTimeline: (() -> Void)? = nil,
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
        self.onReturnFocusToTimeline = onReturnFocusToTimeline
        self.state = state
        self.interaction = interaction
    }
}
