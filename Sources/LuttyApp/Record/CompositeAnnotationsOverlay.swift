import AppKit
import LuttyComposite
import LuttyCore
import SwiftUI

/// Interactive direct-manipulation overlay for timed teaching annotations (Highlight, Arrow, Step)
/// mounted over `CompositeCanvasView` when paused in Composite.
///
/// The pixels of each annotation are drawn solely by `CompositeRenderer` so preview, export, and Save Frame
/// match exactly; this overlay draws only selection outlines, move targets, and resize/endpoint drag handles.
struct CompositeAnnotationsOverlay: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine
    let canvasSize: CGSize
    var interactive: Bool = true

    @MainActor
    private final class DragState: ObservableObject {
        @Published var activeID: String?
        @Published var startAnnotation: CompositeAnnotation?
        @Published var activeHandle: CompositeResizeHandle?
        @Published var activeEndpoint: ArrowEndpoint?
        @Published var isMoving = false
    }

    private enum ArrowEndpoint: Equatable {
        case start
        case end
    }

    @StateObject private var drag = DragState()

    var body: some View {
        let items = composite.annotationCanvasItems(at: playback.currentTime, displaySize: canvasSize)
        ZStack(alignment: .topLeading) {
            ForEach(items) { item in
                annotationHitAndChrome(for: item)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        .onExitCommand {
            if drag.activeID != nil {
                resetDrag()
                composite.cancelPreviewedAnnotation()
            } else if composite.selectedAnnotationID != nil {
                composite.selectAnnotation(nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.annotations.overlay")
    }

    @ViewBuilder
    private func annotationHitAndChrome(for item: CompositeAnnotationCanvasItem) -> some View {
        let annotation = item.annotation
        let isSelected = composite.selectedAnnotationID == annotation.id

        Group {
            switch annotation.kind {
            case .highlight, .step:
                boxAnnotationView(item: item, isSelected: isSelected)
            case .arrow:
                arrowAnnotationView(item: item, isSelected: isSelected)
            }
        }
    }

    @ViewBuilder
    private func boxAnnotationView(item: CompositeAnnotationCanvasItem, isSelected: Bool) -> some View {
        let annotation = item.annotation
        let rawRect = item.displayRect
        let hitRect: CGRect = if annotation.kind == .step {
            let side = max(24, min(rawRect.width, rawRect.height))
            CGRect(x: rawRect.midX - side * 0.5, y: rawRect.midY - side * 0.5, width: side, height: side)
        } else {
            CGRect(
                x: rawRect.minX,
                y: rawRect.minY,
                width: max(20, rawRect.width),
                height: max(20, rawRect.height)
            )
        }

        ZStack(alignment: .topLeading) {
            // Move target + selection ring
            Group {
                if annotation.kind == .step {
                    Circle()
                        .fill(Color.clear)
                        .overlay {
                            if isSelected {
                                Circle()
                                    .strokeBorder(
                                        LuttyTheme.accent,
                                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                                    )
                            }
                        }
                } else {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(Color.clear)
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                    .strokeBorder(
                                        LuttyTheme.accent,
                                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                                    )
                            }
                        }
                }
            }
            .frame(width: hitRect.width, height: hitRect.height)
            .contentShape(Rectangle())
            .offset(x: hitRect.minX, y: hitRect.minY)
            .allowsHitTesting(interactive)
            .onTapGesture {
                guard interactive else { return }
                composite.selectAnnotation(annotation.id)
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        guard interactive else { return }
                        if !drag.isMoving || drag.activeID != annotation.id {
                            composite.selectAnnotation(annotation.id)
                            drag.isMoving = true
                            drag.activeID = annotation.id
                            drag.startAnnotation = annotation
                        }
                        guard let start = drag.startAnnotation else { return }
                        let delta = normalizedDelta(from: value.translation, item: item)
                        composite.previewAnnotation(id: annotation.id) { current in
                            current = start
                            CompositeWorkspace.translateAnnotation(&current, dx: delta.dx, dy: delta.dy)
                        }
                    }
                    .onEnded { _ in
                        guard drag.isMoving, drag.activeID == annotation.id else { return }
                        resetDrag()
                        composite.commitPreviewedAnnotation(label: "Move \(annotation.kind.title)")
                    }
            )
            .accessibilityLabel(annotation.displayTitle())
            .accessibilityValue(isSelected ? "Selected" : "Annotation")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            if interactive && isSelected {
                LuttyResizeHandles(
                    rect: hitRect,
                    tint: LuttyTheme.accent,
                    onDragChanged: { handle, value in
                        if drag.activeHandle != handle || drag.activeID != annotation.id {
                            drag.activeID = annotation.id
                            drag.activeHandle = handle
                            drag.startAnnotation = annotation
                        }
                        guard let start = drag.startAnnotation else { return }
                        let delta = normalizedDelta(from: value.translation, item: item)
                        let lockAspect = annotation.kind == .step || NSEvent.modifierFlags.contains(.shift)
                        let resized = CompositeLayoutGeometry.resize(
                            frame: start.rect,
                            handle: handle,
                            deltaX: delta.dx,
                            deltaY: delta.dy,
                            canvasSize: item.logicalCanvasSize,
                            lockAspect: lockAspect,
                            symmetricAroundCenter: NSEvent.modifierFlags.contains(.option)
                        )
                        composite.previewAnnotation(id: annotation.id) { current in
                            current.rect = CompositeAnnotation.clampedRect(resized)
                        }
                    },
                    onDragEnded: { _, _ in
                        guard drag.activeID == annotation.id else { return }
                        resetDrag()
                        composite.commitPreviewedAnnotation(label: "Resize \(annotation.kind.title)")
                    },
                    onDragCancelled: {
                        guard drag.activeHandle != nil else { return }
                        resetDrag()
                        composite.cancelPreviewedAnnotation()
                    },
                    sizeText: "\(Int((annotation.rect.width * 100).rounded()))% wide, \(Int((annotation.rect.height * 100).rounded()))% high",
                    onNudgeEditing: { editing in
                        if !editing {
                            composite.commitPreviewedAnnotation(label: "Resize \(annotation.kind.title)")
                        }
                    },
                    onNudge: { handle, right, down in
                        let step = normalizedDelta(
                            from: CGSize(width: CGFloat(right), height: CGFloat(down)),
                            item: item
                        )
                        let resized = CompositeLayoutGeometry.resize(
                            frame: annotation.rect,
                            handle: handle,
                            deltaX: step.dx,
                            deltaY: step.dy,
                            canvasSize: item.logicalCanvasSize,
                            lockAspect: annotation.kind == .step
                        )
                        composite.previewAnnotation(id: annotation.id) { current in
                            current.rect = CompositeAnnotation.clampedRect(resized)
                        }
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func arrowAnnotationView(item: CompositeAnnotationCanvasItem, isSelected: Bool) -> some View {
        let annotation = item.annotation
        let startPt = item.displayArrowStart ?? CGPoint(x: item.displayRect.minX, y: item.displayRect.maxY)
        let endPt = item.displayArrowEnd ?? CGPoint(x: item.displayRect.maxX, y: item.displayRect.minY)
        let shaftBounds = CGRect(
            x: min(startPt.x, endPt.x) - 10,
            y: min(startPt.y, endPt.y) - 10,
            width: max(24, abs(endPt.x - startPt.x) + 20),
            height: max(24, abs(endPt.y - startPt.y) + 20)
        )

        ZStack(alignment: .topLeading) {
            // Arrow body hit + selection outline
            Path { path in
                path.move(to: CGPoint(x: startPt.x - shaftBounds.minX, y: startPt.y - shaftBounds.minY))
                path.addLine(to: CGPoint(x: endPt.x - shaftBounds.minX, y: endPt.y - shaftBounds.minY))
            }
            .stroke(
                isSelected ? LuttyTheme.accent.opacity(0.85) : Color.clear,
                style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
            )
            .frame(width: shaftBounds.width, height: shaftBounds.height)
            .contentShape(
                Path { path in
                    path.move(to: CGPoint(x: startPt.x - shaftBounds.minX, y: startPt.y - shaftBounds.minY))
                    path.addLine(to: CGPoint(x: endPt.x - shaftBounds.minX, y: endPt.y - shaftBounds.minY))
                }
                .strokedPath(StrokeStyle(lineWidth: 22, lineCap: .round))
            )
            .offset(x: shaftBounds.minX, y: shaftBounds.minY)
            .allowsHitTesting(interactive)
            .onTapGesture {
                guard interactive else { return }
                composite.selectAnnotation(annotation.id)
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        guard interactive else { return }
                        if !drag.isMoving || drag.activeID != annotation.id {
                            composite.selectAnnotation(annotation.id)
                            drag.isMoving = true
                            drag.activeID = annotation.id
                            drag.startAnnotation = annotation
                        }
                        guard let start = drag.startAnnotation else { return }
                        let delta = normalizedDelta(from: value.translation, item: item)
                        composite.previewAnnotation(id: annotation.id) { current in
                            current = start
                            CompositeWorkspace.translateAnnotation(&current, dx: delta.dx, dy: delta.dy)
                        }
                    }
                    .onEnded { _ in
                        guard drag.isMoving, drag.activeID == annotation.id else { return }
                        resetDrag()
                        composite.commitPreviewedAnnotation(label: "Move Arrow")
                    }
            )
            .accessibilityLabel(annotation.displayTitle())
            .accessibilityValue(isSelected ? "Selected" : "Arrow annotation")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            if interactive && isSelected {
                arrowEndpointHandle(
                    endpoint: .start,
                    point: startPt,
                    item: item,
                    title: "Arrow tail"
                )
                arrowEndpointHandle(
                    endpoint: .end,
                    point: endPt,
                    item: item,
                    title: "Arrow tip"
                )
            }
        }
    }

    private func arrowEndpointHandle(
        endpoint: ArrowEndpoint,
        point: CGPoint,
        item: CompositeAnnotationCanvasItem,
        title: String
    ) -> some View {
        let annotation = item.annotation
        let coord = endpoint == .start ? annotation.effectiveArrowStart : annotation.effectiveArrowEnd
        let readout = "\(Int((coord.x * 100).rounded()))%, \(Int((coord.y * 100).rounded()))%"
        return Circle()
            .fill(LuttyTheme.primary)
            .overlay { Circle().strokeBorder(LuttyTheme.accent, lineWidth: 2) }
            .frame(width: 10, height: 10)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .luttyDragHandle(
                name: title,
                value: readout,
                focusRadius: 12,
                onEditingChanged: { editing in
                    if !editing {
                        composite.commitPreviewedAnnotation(label: "Move \(title)")
                    }
                },
                onMove: { right, down in
                    let delta = normalizedDelta(
                        from: CGSize(width: CGFloat(right), height: CGFloat(down)),
                        item: item
                    )
                    composite.previewAnnotation(id: annotation.id) { current in
                        if endpoint == .start {
                            let s = current.effectiveArrowStart
                            current.arrowStart = CompositePoint(x: s.x + delta.dx, y: s.y + delta.dy).clampedToUnit()
                        } else {
                            let e = current.effectiveArrowEnd
                            current.arrowEnd = CompositePoint(x: e.x + delta.dx, y: e.y + delta.dy).clampedToUnit()
                        }
                    }
                }
            )
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if drag.activeEndpoint != endpoint || drag.activeID != annotation.id {
                            drag.activeID = annotation.id
                            drag.activeEndpoint = endpoint
                            drag.startAnnotation = annotation
                        }
                        guard let start = drag.startAnnotation else { return }
                        let delta = normalizedDelta(from: value.translation, item: item)
                        composite.previewAnnotation(id: annotation.id) { current in
                            if endpoint == .start {
                                let base = start.effectiveArrowStart
                                current.arrowStart = CompositePoint(
                                    x: base.x + delta.dx,
                                    y: base.y + delta.dy
                                ).clampedToUnit()
                            } else {
                                let base = start.effectiveArrowEnd
                                current.arrowEnd = CompositePoint(
                                    x: base.x + delta.dx,
                                    y: base.y + delta.dy
                                ).clampedToUnit()
                            }
                        }
                    }
                    .onEnded { _ in
                        guard drag.activeID == annotation.id else { return }
                        resetDrag()
                        composite.commitPreviewedAnnotation(label: "Resize Arrow")
                    }
            )
    }

    /// Converts a drag translation in display points into normalized delta in the annotation's own anchor space.
    private func normalizedDelta(
        from displayTranslation: CGSize,
        item: CompositeAnnotationCanvasItem
    ) -> (dx: Double, dy: Double) {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return (0, 0) }
        let logicalDX = displayTranslation.width * item.logicalCanvasSize.width / canvasSize.width
        let logicalDY = displayTranslation.height * item.logicalCanvasSize.height / canvasSize.height
        if let placement = item.slotPlacement {
            let p0 = placement.sourceTopLeftPoint(forCanvasTopLeft: .zero, canvasHeight: item.logicalCanvasSize.height)
            let p1 = placement.sourceTopLeftPoint(
                forCanvasTopLeft: CGPoint(x: logicalDX, y: logicalDY),
                canvasHeight: item.logicalCanvasSize.height
            )
            return (p1.x - p0.x, p1.y - p0.y)
        }
        return (
            Double(logicalDX / item.logicalCanvasSize.width),
            Double(logicalDY / item.logicalCanvasSize.height)
        )
    }

    private func resetDrag() {
        drag.activeID = nil
        drag.startAnnotation = nil
        drag.activeHandle = nil
        drag.activeEndpoint = nil
        drag.isMoving = false
    }
}
