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

    private enum Part: Equatable {
        case body, arrowStart, arrowEnd
        case handle(CompositeResizeHandle)
    }

    @MainActor
    private final class DragState: ObservableObject {
        var part: Part?
        var start: CompositeAnnotation?
        /// Where the drag that Escape ended began. The rest of that drag does nothing.
        var cancelledFrom: CGPoint?
        var location: CGPoint?
    }

    @StateObject private var drag = DragState()
    @GestureState private var isPressed = false

    var body: some View {
        let items = composite.annotationCanvasItems(at: playback.currentTime, displaySize: canvasSize)
        ZStack(alignment: .topLeading) {
            ForEach(items) { item in
                annotationHitAndChrome(for: item)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
        // Escape deselects the callout and puts it back.
        .onChange(of: composite.selectedAnnotationID) { _, selected in
            guard let start = drag.start, start.id != selected else { return }
            drag.cancelledFrom = drag.location
            cancelDrag()
        }
        .onChange(of: isPressed) { _, pressed in
            if !pressed { cancelDrag() }
        }
        .onDisappear { cancelDrag() }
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
                moveGesture(item)
            )
            .accessibilityLabel(item.placed.displayTitle)
            .accessibilityValue(isSelected ? "Selected" : "Annotation")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            if interactive && isSelected {
                LuttyResizeHandles(
                    rect: hitRect,
                    tint: LuttyTheme.accent,
                    onDragChanged: { handle, value in
                        guard let start = dragStart(annotation, part: .handle(handle), value: value) else { return }
                        let resized = resizedRect(
                            start, item: item, handle: handle, by: value.translation,
                            lockAspect: annotation.kind == .step || NSEvent.modifierFlags.contains(.shift),
                            symmetric: NSEvent.modifierFlags.contains(.option)
                        )
                        composite.previewAnnotation(id: annotation.id) { $0.rect = resized }
                    },
                    onDragEnded: { _, _ in commitDrag(label: "Resize \(annotation.kind.title)") },
                    onDragCancelled: { cancelDrag() },
                    sizeText: "\(Int((annotation.rect.width * 100).rounded()))% wide, \(Int((annotation.rect.height * 100).rounded()))% high",
                    onNudgeEditing: { editing in
                        if !editing {
                            composite.commitPreviewedAnnotation(label: "Resize \(annotation.kind.title)")
                        }
                    },
                    onNudge: { handle, right, down in
                        let resized = resizedRect(
                            annotation, item: item, handle: handle,
                            by: CGSize(width: CGFloat(right), height: CGFloat(down)),
                            lockAspect: annotation.kind == .step, symmetric: false
                        )
                        composite.previewAnnotation(id: annotation.id) { $0.rect = resized }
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
                moveGesture(item)
            )
            .accessibilityLabel(item.placed.displayTitle)
            .accessibilityValue(isSelected ? "Selected" : "Arrow annotation")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)

            if interactive && isSelected {
                arrowEndpointHandle(
                    endpoint: .arrowStart,
                    point: startPt,
                    item: item,
                    title: "Arrow tail"
                )
                arrowEndpointHandle(
                    endpoint: .arrowEnd,
                    point: endPt,
                    item: item,
                    title: "Arrow tip"
                )
            }
        }
    }

    private func arrowEndpointHandle(
        endpoint: Part,
        point: CGPoint,
        item: CompositeAnnotationCanvasItem,
        title: String
    ) -> some View {
        let annotation = item.annotation
        let coord = endpoint == .arrowStart ? annotation.effectiveArrowStart : annotation.effectiveArrowEnd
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
                    moveEndpoint(endpoint, of: annotation, by: delta)
                }
            )
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .updating($isPressed) { _, pressed, _ in pressed = true }
                    .onChanged { value in
                        guard let start = dragStart(annotation, part: endpoint, value: value) else { return }
                        moveEndpoint(endpoint, of: start, by: normalizedDelta(from: value.translation, item: item))
                    }
                    .onEnded { _ in commitDrag(label: "Resize Arrow") }
            )
    }

    private func moveEndpoint(_ endpoint: Part, of start: CompositeAnnotation, by delta: (dx: Double, dy: Double)) {
        let from = endpoint == .arrowStart ? start.effectiveArrowStart : start.effectiveArrowEnd
        let to = CompositePoint(x: from.x + delta.dx, y: from.y + delta.dy).clampedToUnit()
        composite.previewAnnotation(id: start.id) { current in
            if endpoint == .arrowStart { current.arrowStart = to } else { current.arrowEnd = to }
        }
    }

    private func moveGesture(_ item: CompositeAnnotationCanvasItem) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard let start = dragStart(item.annotation, part: .body, value: value) else { return }
                let delta = normalizedDelta(from: value.translation, item: item)
                composite.previewAnnotation(id: start.id) { current in
                    current = start
                    CompositeWorkspace.translateAnnotation(&current, dx: delta.dx, dy: delta.dy)
                }
            }
            .onEnded { _ in commitDrag(label: "Move \(item.annotation.kind.title)") }
    }

    /// The rectangle after dragging `handle`, in the callout's own space. In a mirrored slot the handle on the right of
    /// the screen is the picture's left edge.
    private func resizedRect(
        _ start: CompositeAnnotation, item: CompositeAnnotationCanvasItem, handle: CompositeResizeHandle,
        by translation: CGSize, lockAspect: Bool, symmetric: Bool
    ) -> CompositeRect {
        let delta = normalizedDelta(from: translation, item: item)
        return CompositeAnnotation.clampedRect(CompositeLayoutGeometry.resize(
            frame: start.rect,
            handle: item.slotPlacement?.isMirrored == true ? handle.mirrored : handle,
            deltaX: delta.dx,
            deltaY: delta.dy,
            canvasSize: item.slotPlacement?.rawSourceExtent.size ?? item.logicalCanvasSize,
            lockAspect: lockAspect,
            symmetricAroundCenter: symmetric
        ))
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

    /// The callout as it was when this drag began, or `nil` once Escape has ended the drag.
    private func dragStart(_ annotation: CompositeAnnotation, part: Part, value: DragGesture.Value) -> CompositeAnnotation? {
        guard interactive, value.startLocation != drag.cancelledFrom else { return nil }
        if drag.start?.id != annotation.id || drag.part != part {
            composite.selectAnnotation(annotation.id)
            drag.start = annotation
            drag.part = part
            drag.location = value.startLocation
            drag.cancelledFrom = nil
        }
        return drag.start
    }

    private func commitDrag(label: String) {
        guard drag.start != nil else { return }
        drag.start = nil
        drag.part = nil
        composite.commitPreviewedAnnotation(label: label)
    }

    private func cancelDrag() {
        guard drag.start != nil else { return }
        drag.start = nil
        drag.part = nil
        composite.cancelPreviewedAnnotation()
    }
}

private extension CompositeResizeHandle {
    var mirrored: CompositeResizeHandle {
        switch self {
        case .topLeft: .topRight
        case .topRight: .topLeft
        case .left: .right
        case .right: .left
        case .bottomLeft: .bottomRight
        case .bottomRight: .bottomLeft
        case .top, .bottom: self
        }
    }
}
