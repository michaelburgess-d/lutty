import LuttyComposite
import LuttyCore
import LuttyTimeline
import SwiftUI

/// Timed callouts track in `CompositeTimeline`.
///
/// One drag on a bar moves its timing; one drag on either edge handle trims its start or end;
/// Escape cancels the drag; arrow keys and VoiceOver step by one frame via `luttyDragHandle`.
struct CompositeAnnotationsTimelineTrack: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var nleState: NLETimelineViewState
    let contentWidth: CGFloat
    let pixelsPerSecond: Double
    let totalDuration: Double
    let height: CGFloat

    @MainActor
    private final class TimingDragState: ObservableObject {
        @Published var activeID: String?
        @Published var mode: Mode?
        var initial: CompositePlacedAnnotation?
        var token: Int?
        var startLocation: CGPoint?
    }

    private enum Mode: Equatable {
        case move
        case trimStart
        case trimEnd
    }

    @StateObject private var drag = TimingDragState()
    @GestureState private var isPressed = false

    var body: some View {
        let shown = composite.placedAnnotations.filter { $0.isShown && $0.startSeconds < totalDuration }
        let frameStep = 1.0 / max(1.0, composite.project.output.frameRate.value)

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.65))
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(LuttyTheme.divider)
                }

            ForEach(shown) { placed in
                annotationBar(placed, frameStep: frameStep)
            }
        }
        .frame(width: contentWidth, height: height)
        .onChange(of: isPressed) { _, pressed in
            guard !pressed, drag.activeID != nil else { return }
            drag.activeID = nil
            drag.mode = nil
            if nleState.drag.isLive(drag.token) {
                nleState.drag.cancel()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Callouts track")
        .accessibilityIdentifier("lutty.composite.timeline.annotations")
    }

    private func annotationBar(_ placed: CompositePlacedAnnotation, frameStep: Double) -> some View {
        let annotation = placed.annotation
        let isSelected = composite.selectedAnnotationID == annotation.id
        let masterStart = placed.startSeconds
        let masterEnd = max(masterStart, min(totalDuration, placed.endSeconds))
        let barX = CGFloat(NLETimelineGeometry.x(forTime: masterStart, pixelsPerSecond: pixelsPerSecond))
        let barEndX = CGFloat(NLETimelineGeometry.x(forTime: masterEnd, pixelsPerSecond: pixelsPerSecond))
        let barW = max(24, min(max(24, contentWidth - barX), barEndX - barX))
        let barH = max(16, height - 3)
        let title = placed.displayTitle
        let timeSummary = "\(LuttyTimeFormat.tenths(masterStart)) to \(LuttyTimeFormat.tenths(masterEnd))"

        let trimHandleW: CGFloat = min(24, barW / 3)

        return ZStack(alignment: .leading) {
            // Body move target
            HStack(spacing: 3) {
                if let n = placed.stepNumber {
                    Text("\(n)")
                        .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
                        .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.primary)
                } else {
                    Image(systemName: annotation.kind == .highlight ? "rectangle.dashed" : "arrow.up.right")
                        .font(LuttyTheme.microFont)
                        .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                }
                Text(annotation.trimmedLabel ?? annotation.kind.title)
                    .font(LuttyTheme.microFont.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 6)
            .frame(width: barW, height: barH, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(isSelected ? LuttyTheme.accent.opacity(0.28) : LuttyTheme.raised)
            )
            .overlay {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(Rectangle())
            .luttyDragHandle(
                name: "\(title), timing",
                value: timeSummary,
                step: frameStep,
                onEditingChanged: { editing in
                    if editing {
                        composite.selectAnnotation(annotation.id)
                    } else {
                        composite.commitPreviewedAnnotation(label: "Move \(annotation.kind.title) Timing")
                    }
                },
                onStep: { delta in
                    composite.previewAnnotationTiming(id: annotation.id, start: masterStart + delta)
                }
            )
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { composite.selectAnnotation(annotation.id, seekToVisible: true) }
            .onTapGesture {
                composite.selectAnnotation(annotation.id, seekToVisible: true)
            }
            .gesture(timingDrag(for: placed, mode: .move))
            .optionTooltip(
                title,
                detail: "\(timeSummary). Drag sideways to move in time, or drag an edge to change how long it shows."
            )

            trimHandle(placed, name: "\(title), start", seconds: masterStart, mode: .trimStart,
                       frameStep: frameStep, width: trimHandleW, height: barH)
            trimHandle(placed, name: "\(title), end", seconds: masterEnd, mode: .trimEnd,
                       frameStep: frameStep, width: trimHandleW, height: barH)
                .offset(x: max(0, barW - trimHandleW))
        }
        .frame(width: barW, height: barH, alignment: .leading)
        .offset(x: barX)
        .zIndex(isSelected ? 2 : 1)
    }

    private func trimHandle(
        _ placed: CompositePlacedAnnotation, name: String, seconds: Double, mode: Mode,
        frameStep: Double, width: CGFloat, height: CGFloat
    ) -> some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .luttyDragHandle(
                name: name,
                value: LuttyTimeFormat.tenths(seconds),
                step: frameStep,
                onEditingChanged: { editing in
                    if editing {
                        composite.selectAnnotation(placed.id)
                    } else {
                        composite.commitPreviewedAnnotation(label: "Trim \(placed.annotation.kind.title) Timing")
                    }
                },
                onStep: { preview(placed, mode: mode, by: $0) }
            )
            .gesture(timingDrag(for: placed, mode: mode))
            .optionTooltip(
                name,
                detail: mode == .trimStart
                    ? "Drag to change when this callout appears."
                    : "Drag to change when this callout ends."
            )
    }

    private func preview(_ initial: CompositePlacedAnnotation, mode: Mode, by delta: Double) {
        switch mode {
        case .move:
            composite.previewAnnotationTiming(id: initial.id, start: initial.startSeconds + delta)
        case .trimStart:
            composite.previewAnnotationTiming(id: initial.id, start: initial.startSeconds + delta, end: initial.endSeconds)
        case .trimEnd:
            composite.previewAnnotationTiming(id: initial.id, end: initial.endSeconds + delta)
        }
    }

    private func timingDrag(for placed: CompositePlacedAnnotation, mode: Mode) -> some Gesture {
        let annotation = placed.annotation
        return DragGesture(minimumDistance: 2)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard pixelsPerSecond > 0 else { return }
                if drag.activeID != annotation.id || drag.mode != mode || drag.startLocation != value.startLocation {
                    drag.startLocation = value.startLocation
                    drag.activeID = annotation.id
                    drag.mode = mode
                    drag.initial = placed
                    composite.selectAnnotation(annotation.id)
                    drag.token = nleState.drag.begin { composite.cancelPreviewedAnnotation() }
                }
                guard nleState.drag.isLive(drag.token), let initial = drag.initial else { return }
                preview(initial, mode: mode, by: Double(value.translation.width) / pixelsPerSecond)
            }
            .onEnded { _ in
                guard drag.activeID == annotation.id else { return }
                let completedMode = drag.mode
                drag.activeID = nil
                drag.mode = nil
                guard nleState.drag.isLive(drag.token) else { return }
                nleState.drag.finish()
                let label = completedMode == .move
                    ? "Move \(annotation.kind.title) Timing"
                    : "Trim \(annotation.kind.title) Timing"
                composite.commitPreviewedAnnotation(label: label)
            }
    }
}
