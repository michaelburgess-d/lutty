import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

// MARK: - NLETimelineRuler

/// Adaptive Retina pixel-aligned time ruler with optional beat grid ticks, hover indicator,
/// playhead cap, and precision magnetic-snap scrubbing.
package struct NLETimelineRuler: View {
    package let duration: Double
    package let frameRate: Double
    package let playheadTime: Double
    package let pixelsPerSecond: Double
    package let contentWidth: CGFloat
    package var viewportWidth: CGFloat = 0
    package let height: CGFloat
    package let beatGrid: [Double]?
    package let snapTargets: [NLESnapTarget]
    package let snappingEnabled: Bool
    package let canScrub: Bool
    package var compact: Bool = false
    package let state: NLETimelineViewState
    package let onScrub: (Double, NLEScrubPhase) -> Void

    @Environment(\.displayScale) private var displayScale
    @StateObject private var scrubState = NLEScrubGestureState()
    @GestureState private var isDraggingScrub = false

    package var body: some View {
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
            NLERulerHoverHairline(
                state: state,
                duration: duration,
                pixelsPerSecond: pixelsPerSecond,
                height: height,
                displayScale: scale
            )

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
        .gesture(scrubGesture)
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
        .luttyDragHandle(
            name: "Timeline ruler",
            value: NLETimelineView.formatTimecode(playheadTime),
            focusable: canScrub,
            directions: [],
            onAdjust: canScrub ? { (steps: Int) in movePlayhead(by: Double(steps)) } : nil,
            onMove: { right, down in
                movePlayhead(by: Double(right - down) / max(1, frameRate))
            }
        )
        .help("Click or drag along the ruler to scrub.")
    }

    /// Arrow keys move by a frame. VoiceOver moves by a second, or a long clip would take thousands of steps.
    private func movePlayhead(by seconds: Double) {
        guard canScrub, duration > 0 else { return }
        onScrub(min(duration, max(0, playheadTime + seconds)), .ended)
    }

    private var scrubGesture: some Gesture {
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
                    enabled: nleSnaps(snappingEnabled),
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
                    enabled: nleSnaps(snappingEnabled),
                    excludingKinds: [.playhead]
                )
                let resolvedTime = snap?.snappedTime ?? rawTime
                scrubState.lastTime = resolvedTime
                scrubState.isScrubbing = false
                state.activeSnapGuide = nil
                onScrub(resolvedTime, .ended)
            }
    }

    package init(
        duration: Double,
        frameRate: Double,
        playheadTime: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        viewportWidth: CGFloat = 0,
        height: CGFloat,
        beatGrid: [Double]?,
        snapTargets: [NLESnapTarget],
        snappingEnabled: Bool,
        canScrub: Bool,
        compact: Bool = false,
        state: NLETimelineViewState,
        onScrub: @escaping (Double, NLEScrubPhase) -> Void
    ) {
        self.duration = duration
        self.frameRate = frameRate
        self.playheadTime = playheadTime
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.viewportWidth = viewportWidth
        self.height = height
        self.beatGrid = beatGrid
        self.snapTargets = snapTargets
        self.snappingEnabled = snappingEnabled
        self.canScrub = canScrub
        self.compact = compact
        self.state = state
        self.onScrub = onScrub
    }
}

/// The only ruler view that reads `hoveredTime`, so a pointer move redraws this line and nothing else.
private struct NLERulerHoverHairline: View {
    let state: NLETimelineViewState
    let duration: Double
    let pixelsPerSecond: Double
    let height: CGFloat
    let displayScale: Double

    var body: some View {
        if let hovered = state.hoveredTime, duration > 0, pixelsPerSecond > 0, hovered >= 0, hovered <= duration {
            let hx = CGFloat(NLETimelineGeometry.x(forTime: hovered, pixelsPerSecond: pixelsPerSecond, displayScale: displayScale))
            Rectangle()
                .fill(LuttyTheme.accent.opacity(0.75))
                .frame(width: 1, height: height)
                .offset(x: hx)
                .allowsHitTesting(false)
        }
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
            // 11 pt monospaced digits are under 7 pt wide.
            let labelCharacterWidth: CGFloat = 7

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
                if tick.isMajor, let label = tick.label,
                   globalX + 3 + CGFloat(label.count) * labelCharacterWidth <= totalContentWidth {
                    let text = Text(label)
                        .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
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
                    context.stroke(beatLine, with: .color(LuttyTheme.success.opacity(0.7)), lineWidth: 1.25)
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
