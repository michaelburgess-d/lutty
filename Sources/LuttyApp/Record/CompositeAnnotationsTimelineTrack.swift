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
        @Published var initialStartSeconds: Double = 0
        @Published var initialEndSeconds: Double = 0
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
        let ordered = composite.annotationsOrderedByTime
        let frameStep = 1.0 / max(1.0, composite.project.output.frameRate.value)

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.65))
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(LuttyTheme.divider)
                }

            ForEach(ordered) { annotation in
                annotationBar(annotation, frameStep: frameStep)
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

    private func annotationBar(_ annotation: CompositeAnnotation, frameStep: Double) -> some View {
        let isSelected = composite.selectedAnnotationID == annotation.id
        let masterStart = max(0, min(totalDuration, composite.project.masterStartSeconds(for: annotation)))
        let masterEnd = max(masterStart, min(totalDuration, composite.project.masterEndSeconds(for: annotation)))
        let barX = CGFloat(NLETimelineGeometry.x(forTime: masterStart, pixelsPerSecond: pixelsPerSecond))
        let barEndX = CGFloat(NLETimelineGeometry.x(forTime: masterEnd, pixelsPerSecond: pixelsPerSecond))
        let barW = max(24, min(max(24, contentWidth - barX), barEndX - barX))
        let barH = max(16, height - 3)
        let title = annotation.displayTitle()
        let timeSummary = "\(LuttyTimeFormat.tenths(masterStart)) to \(LuttyTimeFormat.tenths(masterEnd))"

        let trimHandleW: CGFloat = min(10, barW * 0.25)

        return ZStack(alignment: .leading) {
            // Body move target
            HStack(spacing: 3) {
                if annotation.kind == .step, let n = annotation.stepNumber {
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
                    let dur = max(CompositeAnnotation.minimumDurationSeconds, annotation.durationSeconds)
                    let nextStart = max(0, annotation.startSeconds + delta)
                    composite.previewAnnotation(id: annotation.id) { item in
                        item.startSeconds = nextStart
                        item.endSeconds = nextStart + dur
                    }
                }
            )
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { composite.selectAnnotation(annotation.id, seekToVisible: true) }
            .onTapGesture {
                composite.selectAnnotation(annotation.id, seekToVisible: true)
            }
            .gesture(timingDrag(for: annotation, mode: .move))
            .optionTooltip(
                title,
                detail: "\(timeSummary). Drag sideways to move in time, or drag an edge to change how long it shows."
            )

            // Leading trim handle (start time)
            Rectangle()
                .fill(Color.clear)
                .frame(width: trimHandleW, height: barH)
                .contentShape(Rectangle())
                .gesture(timingDrag(for: annotation, mode: .trimStart))
                .accessibilityLabel("\(title), start time")
                .accessibilityValue(LuttyTimeFormat.tenths(masterStart))
                .optionTooltip("\(title) Start", detail: "Drag to change when this callout appears.")

            // Trailing trim handle (end time)
            Rectangle()
                .fill(Color.clear)
                .frame(width: trimHandleW, height: barH)
                .contentShape(Rectangle())
                .offset(x: max(0, barW - trimHandleW))
                .gesture(timingDrag(for: annotation, mode: .trimEnd))
                .accessibilityLabel("\(title), end time")
                .accessibilityValue(LuttyTimeFormat.tenths(masterEnd))
                .optionTooltip("\(title) End", detail: "Drag to change when this callout ends.")
        }
        .frame(width: barW, height: barH, alignment: .leading)
        .offset(x: barX)
        .zIndex(isSelected ? 2 : 1)
    }

    private func timingDrag(for annotation: CompositeAnnotation, mode: Mode) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard pixelsPerSecond > 0 else { return }
                if drag.activeID != annotation.id || drag.mode != mode || drag.startLocation != value.startLocation {
                    drag.startLocation = value.startLocation
                    drag.activeID = annotation.id
                    drag.mode = mode
                    drag.initialStartSeconds = annotation.startSeconds
                    drag.initialEndSeconds = annotation.endSeconds
                    composite.selectAnnotation(annotation.id)
                    drag.token = nleState.drag.begin { composite.cancelPreviewedAnnotation() }
                }
                guard nleState.drag.isLive(drag.token) else { return }
                let deltaSeconds = Double(value.translation.width) / pixelsPerSecond
                let minDur = CompositeAnnotation.minimumDurationSeconds
                let nextStart: Double
                let nextEnd: Double
                switch mode {
                case .move:
                    let dur = max(minDur, drag.initialEndSeconds - drag.initialStartSeconds)
                    nextStart = max(0, drag.initialStartSeconds + deltaSeconds)
                    nextEnd = nextStart + dur
                case .trimStart:
                    let maxStart = max(0, drag.initialEndSeconds - minDur)
                    nextStart = min(maxStart, max(0, drag.initialStartSeconds + deltaSeconds))
                    nextEnd = drag.initialEndSeconds
                case .trimEnd:
                    nextStart = drag.initialStartSeconds
                    nextEnd = max(drag.initialStartSeconds + minDur, drag.initialEndSeconds + deltaSeconds)
                }
                let roundedStart = (nextStart * 100.0).rounded() / 100.0
                let roundedEnd = max(roundedStart + minDur, (nextEnd * 100.0).rounded() / 100.0)
                composite.previewAnnotation(id: annotation.id) { item in
                    item.startSeconds = roundedStart
                    item.endSeconds = roundedEnd
                }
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
