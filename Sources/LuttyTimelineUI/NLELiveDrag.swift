import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttyTimeline
import SwiftUI

// MARK: - The drag in progress

/// The one drag happening on a timeline. It gives every handle the same Escape, playhead snapping and undo grouping,
/// and publishes a trim to the few small views that draw it.
@MainActor
package final class NLELiveDrag: ObservableObject {
    package struct Trim: Equatable {
        package let preview: NLETrimPreview
        package let title: String
        package let isFreeze: Bool

        package var readout: String {
            SingleClipShotNaming.trimTooltip(title: title, edgeTime: max(0, preview.edgeTime),
                                             deltaSeconds: preview.deltaSeconds, newDuration: preview.newDuration,
                                             isFreeze: isFreeze)
        }
    }

    @Published package private(set) var trim: Trim?
    package private(set) var isActive = false

    // MARK: Set once by the owner of the timeline

    /// The playhead, read when a drag starts so the lanes needn't redraw as it moves.
    package var playhead: () -> Double? = { nil }
    /// Works out a trim without making it, and shows its new first or last frame.
    package var previewTrim: ((_ itemID: String, _ edge: NLETrimEdge, _ delta: Double) -> NLETrimPreview?)?
    /// A trim drag ended. False when it was cancelled or changed nothing, so everything goes back.
    package var trimEnded: (_ committed: Bool) -> Void = { _ in }
    /// Brackets a held arrow key or a run of steps on a handle, for one undo step.
    package var stepsEditing: (Bool) -> Void = { _ in }

    private var token = 0
    private var onCancel: (() -> Void)?

    package init() {}

    /// Starts a drag. `onCancel` puts back whatever the drag shows. Pass the result to `isLive` on every move: after
    /// Escape it is false, and the rest of the gesture must do nothing.
    package func begin(onCancel: @escaping () -> Void) -> Int {
        cancel()
        token += 1
        isActive = true
        self.onCancel = onCancel
        return token
    }

    package func isLive(_ token: Int?) -> Bool { isActive && token == self.token }

    package func showTrim(_ trim: Trim) {
        if self.trim != trim { self.trim = trim }
    }

    /// The gesture ended by itself.
    package func finish() {
        isActive = false
        onCancel = nil
        if trim != nil { trim = nil }
    }

    /// Escape, or the gesture was taken away. Returns whether there was a drag to cancel.
    @discardableResult
    package func cancel() -> Bool {
        guard isActive else { return false }
        let undo = onCancel
        finish()
        undo?()
        return true
    }
}

/// Snapping is off while ⌘ is held.
@MainActor
func nleSnaps(_ enabled: Bool) -> Bool {
    enabled && !NSEvent.modifierFlags.contains(.command)
}

// MARK: - Drawing a trim

/// What a trim would change, drawn over a lane: footage that would go is darkened, footage that would come back is
/// outlined, and a line marks the edge under the pointer.
package struct NLETrimDragOverlay: View {
    @ObservedObject package var drag: NLELiveDrag
    package let state: NLETimelineViewState
    package let pixelsPerSecond: Double
    package let contentWidth: CGFloat
    package let viewportWidth: CGFloat
    package let height: CGFloat
    /// The lane with the shot itself. Its sound shows the same shading without the words.
    package let isShotLane: Bool

    package init(drag: NLELiveDrag, state: NLETimelineViewState, pixelsPerSecond: Double, contentWidth: CGFloat,
                 viewportWidth: CGFloat, height: CGFloat, isShotLane: Bool) {
        self.drag = drag
        self.state = state
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.viewportWidth = viewportWidth
        self.height = height
        self.isShotLane = isShotLane
    }

    package var body: some View {
        ZStack(alignment: .topLeading) {
            if let trim = drag.trim, isShotLane || trim.preview.includesAudio {
                if let range = trim.preview.removedRange {
                    Rectangle()
                        .fill(LuttyTheme.canvas.opacity(0.78))
                        .frame(width: width(of: range), height: height)
                        .offset(x: position(range.start))
                }
                if let range = trim.preview.addedRange {
                    Rectangle()
                        .fill(LuttyTheme.accent.opacity(0.22))
                        .overlay {
                            Rectangle().strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        }
                        .frame(width: width(of: range), height: height)
                        .offset(x: position(range.start))
                }
                Rectangle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 2, height: height)
                    .offset(x: min(max(0, position(trim.preview.edgeTime) - 1), max(0, contentWidth - 2)))
                if isShotLane { tooltip(for: trim) }
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func tooltip(for trim: NLELiveDrag.Trim) -> some View {
        let viewport = viewportWidth > 0 ? viewportWidth : state.lastViewportWidth
        return NLETooltipPlacement(
            center: position(trim.preview.edgeTime),
            visibleStart: state.scrollOffset + 2,
            visibleEnd: min(contentWidth, state.scrollOffset + viewport) - 2
        ) {
            Text(trim.readout)
                .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(LuttyTheme.raised.opacity(0.95), in: Capsule())
                .overlay { Capsule().strokeBorder(LuttyTheme.accent.opacity(0.75), lineWidth: 1) }
        }
        .padding(.top, 2)
    }

    private func position(_ time: Double) -> CGFloat { CGFloat(time * pixelsPerSecond) }

    private func width(of range: NLETimeRange) -> CGFloat { max(1, CGFloat(range.duration * pixelsPerSecond)) }
}

/// Centres one view on a point, moving it only as far as needed to stay inside what is on screen.
private struct NLETooltipPlacement: Layout {
    let center: CGFloat
    let visibleStart: CGFloat
    let visibleEnd: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let content = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? content.width, height: content.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let x = NLETimelineGeometry.tooltipOrigin(
            center: Double(center), width: Double(content.sizeThatFits(.unspecified).width),
            visibleStart: Double(visibleStart), visibleEnd: Double(visibleEnd)
        )
        content.place(at: CGPoint(x: bounds.minX + CGFloat(x), y: bounds.minY), proposal: .unspecified)
    }
}

// MARK: - Trim handle

/// One end of a shot: drag it, or focus it and press the arrow keys. It stays put while it is dragged, and
/// `NLETrimDragOverlay` draws where the edge has got to.
struct NLETrimHandleView: View {
    let itemID: String
    let itemTitle: String
    let itemRange: NLETimeRange
    let isFreeze: Bool
    let isSelected: Bool
    let edge: NLETrimEdge
    let width: CGFloat
    let height: CGFloat
    let pixelsPerSecond: Double
    /// One arrow key press, in seconds.
    let nudge: Double
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let state: NLETimelineViewState
    let onCommitDelta: (Double) -> Void

    @StateObject private var handle = Handle()
    @GestureState private var isPressed = false

    @MainActor
    private final class Handle: ObservableObject {
        @Published var isHovered = false
        @Published var isDragging = false
        var token: Int?
        var playhead: Double?
        private var cursorPushed = false

        func setCursorPushed(_ pushed: Bool) {
            guard pushed != cursorPushed else { return }
            if pushed { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            cursorPushed = pushed
        }
    }

    var body: some View {
        let isStart = edge == .leading
        Color.clear
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .overlay(alignment: isStart ? .leading : .trailing) { grip }
            .onHover { inside in
                handle.isHovered = inside
                handle.setCursorPushed(inside)
            }
            .gesture(trimGesture)
            .onChange(of: isPressed) { _, pressed in
                // Reached without `onEnded` when the gesture was taken away.
                if !pressed, handle.isDragging { stop(cancelling: true) }
            }
            .onDisappear {
                handle.isHovered = false
                handle.setCursorPushed(false)
                if handle.isDragging { stop(cancelling: true) }
            }
            .luttyDragHandle(
                name: isStart ? "Start of \(itemTitle)" : "End of \(itemTitle)",
                value: "\(SingleClipShotNaming.formatSeconds(isStart ? itemRange.start : itemRange.end)), "
                    + "shot lasts \(SingleClipShotNaming.formatSeconds(itemRange.duration))",
                step: nudge,
                focusable: isSelected,
                onEditingChanged: state.drag.stepsEditing,
                onStep: onCommitDelta
            )
            .optionTooltip(isStart ? "Trim Start" : "Trim End",
                           detail: "Drag to change where \(itemTitle) \(isStart ? "starts" : "ends"). Hold ⌘ to stop snapping, and press Escape to cancel.")
    }

    private var grip: some View {
        let shows = isSelected || handle.isHovered || handle.isDragging
        return Capsule()
            .fill(LuttyTheme.primary.opacity(handle.isHovered || handle.isDragging ? 1 : 0.85))
            .overlay { Capsule().strokeBorder(LuttyTheme.canvas.opacity(0.7), lineWidth: 0.5) }
            .frame(width: 4, height: max(8, height - 12))
            .padding(.horizontal, 2)
            .opacity(shows ? 1 : 0)
            .allowsHitTesting(false)
    }

    private var trimGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard pixelsPerSecond > 0 else { return }
                if !handle.isDragging { start() }
                guard state.drag.isLive(handle.token) else { return }
                let delta = dragDelta(for: value, updateGuide: true)
                state.drag.showTrim(.init(preview: trimPreview(delta), title: itemTitle, isFreeze: isFreeze))
            }
            .onEnded { value in
                guard handle.isDragging else { return }
                guard state.drag.isLive(handle.token), pixelsPerSecond > 0 else {
                    stop(cancelling: true)
                    return
                }
                let delta = dragDelta(for: value, updateGuide: false)
                let changes = trimPreview(delta).changesItem
                stop(cancelling: !changes)
                if changes {
                    state.drag.trimEnded(true)
                    onCommitDelta(delta)
                }
            }
    }

    private func start() {
        handle.isDragging = true
        handle.playhead = state.drag.playhead()
        handle.token = state.drag.begin { [state] in
            state.activeSnapGuide = nil
            state.drag.trimEnded(false)
        }
    }

    private func stop(cancelling: Bool) {
        // After Escape another drag may own the timeline, and this one has already been put back.
        if state.drag.isLive(handle.token) {
            if cancelling { state.drag.cancel() } else { state.drag.finish() }
            state.activeSnapGuide = nil
        }
        handle.isDragging = false
        handle.token = nil
    }

    private func trimPreview(_ delta: Double) -> NLETrimPreview {
        state.drag.previewTrim?(itemID, edge, delta)
            ?? NLETrimPreview(itemID: itemID, edge: edge, range: itemRange,
                              newDuration: max(0.1, itemRange.duration + (edge == .leading ? -delta : delta)))
    }

    private func dragDelta(for value: DragGesture.Value, updateGuide: Bool) -> Double {
        let from = edge == .leading ? itemRange.start : itemRange.end
        // Dragging left past zero puts back footage before the clip's start, and right past the end what followed it.
        let proposed = from + Double(value.translation.width) / pixelsPerSecond
        let snap = NLETimelineGeometry.dragSnap(
            time: proposed, from: [from], targets: snapTargets, playhead: handle.playhead,
            pixelsPerSecond: pixelsPerSecond, enabled: nleSnaps(snappingEnabled)
        )
        if updateGuide, state.activeSnapGuide != snap { state.activeSnapGuide = snap }
        return (snap?.snappedTime ?? proposed) - from
    }
}

// MARK: - Cutting tool

/// The cutting tool: on while its key is held, with the time under the pointer.
@MainActor
package final class NLECutTool: ObservableObject {
    @Published package private(set) var isActive = false
    /// Where a click would cut, or nil when the pointer is off the lanes.
    @Published package fileprivate(set) var time: Double?
    private var onCut: (() -> Void)?

    package init() {}

    /// `onCut` hears each cut, so letting go of the key afterwards doesn't also count as a tap.
    package func show(onCut: @escaping () -> Void) {
        self.onCut = onCut
        isActive = true
    }

    package func hide() {
        guard isActive else { return }
        isActive = false
        onCut = nil
        time = nil
    }

    fileprivate func didCut() { onCut?() }
}

/// Covers the video and audio lanes. It does nothing until the cutting tool is on, then draws a line at the pointer
/// and cuts where you click.
package struct NLECutToolOverlay: View {
    @ObservedObject package var tool: NLECutTool
    package let state: NLETimelineViewState
    package let duration: Double
    package let pixelsPerSecond: Double
    package let snapTargets: [NLESnapTarget]
    package let snappingEnabled: Bool
    package let onCut: (Double) -> Void

    package init(tool: NLECutTool, state: NLETimelineViewState, duration: Double, pixelsPerSecond: Double,
                 snapTargets: [NLESnapTarget], snappingEnabled: Bool, onCut: @escaping (Double) -> Void) {
        self.tool = tool
        self.state = state
        self.duration = duration
        self.pixelsPerSecond = pixelsPerSecond
        self.snapTargets = snapTargets
        self.snappingEnabled = snappingEnabled
        self.onCut = onCut
    }

    package var body: some View {
        ZStack(alignment: .topLeading) {
            NLECutPointerView(isActive: tool.isActive, onMove: { x in tool.time = x.flatMap(cutTime) }, onClick: { x in
                guard let time = cutTime(x) else { return }
                tool.didCut()
                onCut(time)
            })
            if tool.isActive, let time = tool.time {
                Rectangle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 2)
                    .overlay(alignment: .top) {
                        Image(systemName: "scissors")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.primary)
                            .padding(3)
                            .background(LuttyTheme.raised, in: Circle())
                            .fixedSize()
                    }
                    .offset(x: CGFloat(time * pixelsPerSecond) - 1)
                    .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(tool.isActive)
        .accessibilityHidden(true)
    }

    /// Cutting at an existing cut does nothing, so the line passes over cuts and snaps to everything else.
    private func cutTime(_ x: CGFloat) -> Double? {
        guard pixelsPerSecond > 0, duration > 0 else { return nil }
        let time = Double(x) / pixelsPerSecond
        guard time > 0, time < duration else { return nil }
        return NLETimelineGeometry.dragSnap(
            time: time, from: [], targets: snapTargets.filter { $0.kind != .cut }, playhead: state.drag.playhead(),
            pixelsPerSecond: pixelsPerSecond, enabled: nleSnaps(snappingEnabled)
        )?.snappedTime ?? time
    }
}

private struct NLECutPointerView: NSViewRepresentable {
    let isActive: Bool
    /// The pointer's place across the lanes, or nil when it is elsewhere.
    let onMove: (CGFloat?) -> Void
    let onClick: (CGFloat) -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }

    func updateNSView(_ view: PointerView, context: Context) {
        view.onMove = onMove
        view.onClick = onClick
        view.setActive(isActive)
    }

    final class PointerView: NSView {
        var onMove: (CGFloat?) -> Void = { _ in }
        var onClick: (CGFloat) -> Void = { _ in }
        private var isActive = false
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }

        func setActive(_ active: Bool) {
            guard active != isActive else { return }
            isActive = active
            window?.invalidateCursorRects(for: self)
            updateTrackingAreas()
            guard active else { return }
            // The line shows at once, without waiting for the pointer to move. After this update, because it
            // publishes a change.
            Task { @MainActor [weak self] in self?.reportPointer() }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            tracking = nil
            guard isActive else { return }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func hitTest(_ point: NSPoint) -> NSView? { isActive ? super.hitTest(point) : nil }
        override func resetCursorRects() { if isActive { addCursorRect(visibleRect, cursor: .crosshair) } }
        override func mouseEntered(with event: NSEvent) { reportPointer() }
        override func mouseMoved(with event: NSEvent) { reportPointer() }
        override func mouseDragged(with event: NSEvent) { reportPointer() }
        override func mouseExited(with event: NSEvent) { if isActive { onMove(nil) } }

        override func mouseDown(with event: NSEvent) {
            guard isActive else { return super.mouseDown(with: event) }
            onClick(convert(event.locationInWindow, from: nil).x)
        }

        private func reportPointer() {
            guard isActive, let window else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            onMove(visibleRect.contains(point) ? point.x : nil)
        }
    }
}
