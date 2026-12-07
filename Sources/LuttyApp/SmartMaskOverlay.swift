import AppKit
import LuttyCore
import SwiftUI

/// Interactive viewer overlay for `Click` smart masks (SAM 2.1 Small) and Plan 15 `Object` smart masks:
/// - Click mode: 60 ms debounced hover preview, click (`+` cyan pin), Option-click (`−` orange pin), click-drag box
/// - Object mode: draws detected bounding boxes + `<label> · <pct>%` pills and the bound object's keyframe box in
///   accent, highlights hovered boxes, and binds the smallest containing detected box on click
///
/// All pointer locations map through `FrameTransformStack.viewportToNormalizedSource(_:topLeftOrigin: true)`
/// and saved prompts/boxes map back through `FrameTransformStack.normalizedSourceToViewport(_:topLeftOrigin: true)`
/// so pins and box outlines stay pixel-locked across crop, geometry, zoom, pan, and Retina backing scales.
/// Disambiguates single-click placement from double-click-to-config so click #1 of a double-click
/// never commits an unwanted mask edit or undo step (`A-M2`).
@MainActor
private final class SmartMaskClickCoordinator: ObservableObject {
    private static let doubleClickDistanceTolerance: CGFloat = 6

    private var pendingTask: Task<Void, Never>?
    private var pendingLocation: CGPoint?
    private var pendingAction: (() -> Void)?

    func handleClick(
        at location: CGPoint,
        clickCount: Int,
        onSingleClick: (() -> Void)?,
        onDoubleClick: () -> Void
    ) {
        let isNearPending = pendingLocation.map {
            hypot(location.x - $0.x, location.y - $0.y) < Self.doubleClickDistanceTolerance
        } ?? false

        if clickCount >= 2 || (pendingTask != nil && isNearPending) {
            cancel()
            onDoubleClick()
            return
        }

        // A fast second click elsewhere commits the first click immediately rather than dropping it.
        flushPending()

        let delaySeconds = min(0.22, NSEvent.doubleClickInterval * 0.5)
        let delayNanoseconds = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
        pendingLocation = location
        pendingAction = onSingleClick
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            let action = self.pendingAction
            self.pendingTask = nil
            self.pendingLocation = nil
            self.pendingAction = nil
            action?()
        }
    }

    func flushPending() {
        pendingTask?.cancel()
        pendingTask = nil
        pendingLocation = nil
        let action = pendingAction
        pendingAction = nil
        action?()
    }

    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        pendingLocation = nil
        pendingAction = nil
    }
}

struct SmartMaskOverlay: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var models: ModelStoreController
    @Environment(\.displayScale) private var displayScale
    @StateObject private var interaction = Interaction()
    @StateObject private var clickCoordinator = SmartMaskClickCoordinator()

    private static let boxDragThreshold: CGFloat = 8
    private static let pinDiameter: CGFloat = 16

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    var body: some View {
        if workspace.clickMaskOverlayActive, let layer = workspace.activeClickMaskLayer, let config = layer.smartMask {
            let tokens = config.promptTokenCount
            let atPointLimit = tokens + 1 > SmartMaskPrompt.maximumTokens
            let atBoxLimit = tokens + 2 > SmartMaskPrompt.maximumTokens
            GeometryReader { proxy in
                let mapping = workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                ZStack(alignment: .top) {
                    Canvas { canvas, _ in
                        guard let mapping else { return }
                        drawPrompts(config.prompts, in: &canvas, mapping: mapping)
                        if let dragRect = interaction.activeBoxRect {
                            drawDragBox(dragRect, in: &canvas, blocked: atBoxLimit)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard !interaction.isDragging else { return }
                            guard !atPointLimit, let mapping,
                                  let normalized = Self.viewportToPromptPoint(location, mapping: mapping) else {
                                workspace.clearClickHoverPreview()
                                return
                            }
                            workspace.updateClickHoverPreview(normalizedPoint: normalized)
                        case .ended:
                            workspace.clearClickHoverPreview()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                if interaction.dragStart == nil {
                                    interaction.dragStart = value.startLocation
                                }
                                interaction.dragCurrent = value.location
                                if interaction.activeBoxRect != nil {
                                    workspace.clearClickHoverPreview()
                                }
                            }
                            .onEnded { value in
                                let start = interaction.dragStart ?? value.startLocation
                                let end = value.location
                                interaction.clearDrag()
                                let dist = hypot(end.x - start.x, end.y - start.y)
                                if dist >= Self.boxDragThreshold {
                                    clickCoordinator.cancel()
                                    guard !atBoxLimit, let mapping else { return }
                                    if let box = Self.viewportRectToPromptBox(from: start, to: end, mapping: mapping) {
                                        workspace.addSmartMaskPrompt(box, to: layer.id)
                                    }
                                } else {
                                    let clickCount = NSApp.currentEvent?.clickCount ?? 1
                                    let exclude = NSEvent.modifierFlags.contains(.option)
                                    let layerID = layer.id
                                    let promptPoint: CGPoint? = atPointLimit
                                        ? nil
                                        : mapping.flatMap { Self.viewportToPromptPoint(end, mapping: $0) }
                                    clickCoordinator.handleClick(
                                        at: end,
                                        clickCount: clickCount,
                                        onSingleClick: promptPoint.map { pt in
                                            {
                                                guard workspace.clickMaskOverlayActive else { return }
                                                workspace.addSmartMaskPrompt(
                                                    .point(x: Double(pt.x), y: Double(pt.y), positive: !exclude),
                                                    to: layerID
                                                )
                                            }
                                        },
                                        onDoubleClick: {
                                            workspace.openInspectorSection("styles.mask")
                                        }
                                    )
                                }
                            }
                    )
                    .contextMenu {
                        StyleMaskQuickActionsMenu(workspace: workspace, layer: layer)
                    }
                    .help(atPointLimit
                          ? "Prompt limit reached (\(SmartMaskPrompt.maximumTokens)/\(SmartMaskPrompt.maximumTokens)). Undo or clear points to add more. Double-click to open Mask settings."
                          : "Click to add an object, ⌥-click to exclude, drag a box, or double-click to open Mask settings.")
                    .accessibilityLabel("Click mask selection overlay")
                    .accessibilityValue(promptAccessibilitySummary(config.prompts, atLimit: atPointLimit))

                    if atPointLimit {
                        Text("Prompt limit reached (\(tokens)/\(SmartMaskPrompt.maximumTokens)) — Undo or Clear to add more")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: Capsule())
                            .overlay(Capsule().strokeBorder(LuttyTheme.warning.opacity(0.8), lineWidth: 1))
                            .padding(.top, 10)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .onDisappear {
                clickCoordinator.cancel()
                interaction.clearDrag()
                workspace.clearClickHoverPreview()
            }
        } else if workspace.objectMaskOverlayActive, let layer = workspace.activeObjectMaskLayer {
            objectOverlay(for: layer)
        }
    }

    @ViewBuilder
    private func objectOverlay(for layer: StyleLayerDecision) -> some View {
        let visible = workspace.visibleDetectedObjectsForOverlay
        let objects = visible.objects
        let dimmed = visible.dimmed
        let isLost = workspace.isObjectTrackLostAtPlayhead(for: layer.id)
        let isCorrecting = session.objectCorrectionLayerID == layer.id
        let boundKeyframe = workspace.boundObjectKeyframe(for: layer)
        let rawBoundIndex = dimmed ? nil : workspace.boundObjectIndex(for: layer.id, in: objects)
        let boundIndex = isLost ? nil : rawBoundIndex
        let standaloneBoundKeyframe = (isLost || boundIndex != nil) ? nil : boundKeyframe
        let boundLabel = layer.smartMask?.objectTrack?.name
        let hoveredIndex = dimmed ? nil : session.hoveredObjectIndex
        let isInteractive = !dimmed && !objects.isEmpty

        if !objects.isEmpty || boundKeyframe != nil || isLost {
            GeometryReader { proxy in
                let mapping = workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                let canvasView = Canvas { canvas, canvasSize in
                    guard let mapping else { return }
                    drawObjectBoxes(
                        objects,
                        boundIndex: boundIndex,
                        hoveredIndex: hoveredIndex,
                        standaloneBoundKeyframe: standaloneBoundKeyframe,
                        standaloneBoundLabel: boundLabel,
                        dimmed: dimmed,
                        in: &canvas,
                        canvasSize: canvasSize,
                        mapping: mapping
                    )
                }

                ZStack(alignment: .top) {
                    if isInteractive {
                        let hoveredObject: DetectedObject? = hoveredIndex.flatMap {
                            objects.indices.contains($0) ? objects[$0] : nil
                        }
                        let helpText: String = if isCorrecting {
                            hoveredObject.map {
                                "Click to correct the track with \($0.label) on this frame."
                            } ?? "Click the object on this frame to fix the track from here."
                        } else {
                            hoveredObject.map {
                                "Click to apply this layer to \($0.label) only."
                            } ?? "Click an object box to apply this layer to that object only, or double-click to open Mask settings."
                        }

                        canvasView
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    let hit: Int? = mapping.flatMap { map in
                                        Self.viewportToPromptPoint(location, mapping: map).flatMap { pt in
                                            Self.hitTestObjectIndex(at: pt, in: objects)
                                        }
                                    }
                                    if session.hoveredObjectIndex != hit {
                                        session.hoveredObjectIndex = hit
                                    }
                                case .ended:
                                    if session.hoveredObjectIndex != nil {
                                        session.hoveredObjectIndex = nil
                                    }
                                }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                    .onEnded { value in
                                        let dist = hypot(
                                            value.location.x - value.startLocation.x,
                                            value.location.y - value.startLocation.y
                                        )
                                        guard dist < Self.boxDragThreshold else { return }
                                        let clickCount = NSApp.currentEvent?.clickCount ?? 1
                                        let end = value.location
                                        let layerID = layer.id
                                        let hitObject: DetectedObject? = mapping.flatMap { map in
                                            Self.viewportToPromptPoint(end, mapping: map).flatMap { pt in
                                                Self.hitTestObjectIndex(at: pt, in: objects).map { objects[$0] }
                                            }
                                        }
                                        clickCoordinator.handleClick(
                                            at: end,
                                            clickCount: clickCount,
                                            onSingleClick: hitObject.map { detected in
                                                {
                                                    guard workspace.objectMaskOverlayActive else { return }
                                                    workspace.bindObject(layerID: layerID, detected: detected)
                                                }
                                            },
                                            onDoubleClick: {
                                                workspace.openInspectorSection("styles.mask")
                                            }
                                        )
                                    }
                            )
                            .contextMenu {
                                StyleMaskQuickActionsMenu(
                                    workspace: workspace,
                                    layer: layer,
                                    detectedObject: hoveredObject
                                )
                            }
                            .help(helpText)
                            .accessibilityLabel("Object mask selection overlay")
                            .accessibilityValue(objectAccessibilitySummary(objects: objects, boundLabel: boundLabel))
                    } else {
                        canvasView
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    if isLost && !isCorrecting {
                        Button {
                            workspace.correctObjectTrackHere(layer.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(LuttyTheme.captionFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.warning)
                                    .accessibilityHidden(true)
                                Text("Object lost — click it to correct")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.78), in: Capsule())
                            .overlay(Capsule().strokeBorder(LuttyTheme.warning.opacity(0.85), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 10)
                        .optionTooltip("Correct Here…", detail: "Click the object on this frame to fix the track from here.")
                        .accessibilityLabel("Correct object track at playhead")
                        .accessibilityValue("Object lost")
                    } else if isLost && isCorrecting {
                        let statusText = session.isDetectingObjects
                            ? "Finding objects to correct track…"
                            : "Click the object to correct the track"
                        Text(statusText)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: Capsule())
                            .overlay(Capsule().strokeBorder(LuttyTheme.accent.opacity(0.8), lineWidth: 1))
                            .padding(.top, 10)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .onDisappear {
                clickCoordinator.cancel()
                if session.hoveredObjectIndex != nil {
                    session.hoveredObjectIndex = nil
                }
            }
        }
    }

    // MARK: - Coordinate Mapping (FrameTransformStack)

    /// Converts a SwiftUI top-left viewport point into normalized `[0, 1]^2` top-left oriented source coordinates
    /// matching `SmartMaskPrompt` and `SAM2MatteProvider`.
    private static func viewportToPromptPoint(
        _ viewPoint: CGPoint,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> CGPoint? {
        let drawablePoint = CGPoint(x: viewPoint.x * mapping.scaleX, y: viewPoint.y * mapping.scaleY)
        guard let bottomLeftSource = mapping.stack.viewportToNormalizedSource(drawablePoint, topLeftOrigin: true) else {
            return nil
        }
        return CGPoint(
            x: min(1.0, max(0.0, bottomLeftSource.x)),
            y: min(1.0, max(0.0, 1.0 - bottomLeftSource.y))
        )
    }

    /// Converts a saved normalized `[0, 1]^2` top-left source coordinate back to SwiftUI top-left viewport points.
    private static func promptPointToViewport(
        x: Double,
        y: Double,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> CGPoint? {
        let bottomLeftSource = CGPoint(x: x, y: 1.0 - y)
        guard let drawablePoint = mapping.stack.normalizedSourceToViewport(bottomLeftSource, topLeftOrigin: true) else {
            return nil
        }
        return CGPoint(x: drawablePoint.x / mapping.scaleX, y: drawablePoint.y / mapping.scaleY)
    }

    /// Maps a viewport drag rectangle into a normalized top-left source bounding box, preserving accuracy across
    /// crop, rotation, perspective, zoom, and pan.
    private static func viewportRectToPromptBox(
        from start: CGPoint,
        to end: CGPoint,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> SmartMaskPrompt.Kind? {
        guard let fit = mapping.stack.viewportFit else { return nil }
        let picRect = CGRect(
            x: fit.flippedFrame.minX / mapping.scaleX,
            y: fit.flippedFrame.minY / mapping.scaleY,
            width: fit.flippedFrame.width / mapping.scaleX,
            height: fit.flippedFrame.height / mapping.scaleY
        )
        let rawRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        let clipped = rawRect.intersection(picRect)
        guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { return nil }

        let corners = [
            CGPoint(x: clipped.minX, y: clipped.minY),
            CGPoint(x: clipped.maxX, y: clipped.minY),
            CGPoint(x: clipped.maxX, y: clipped.maxY),
            CGPoint(x: clipped.minX, y: clipped.maxY),
        ]
        let mapped = corners.compactMap { viewportToPromptPoint($0, mapping: mapping) }
        guard mapped.count >= 2 else { return nil }
        let minX = mapped.map(\.x).min() ?? 0
        let maxX = mapped.map(\.x).max() ?? 0
        let minY = mapped.map(\.y).min() ?? 0
        let maxY = mapped.map(\.y).max() ?? 0
        let width = min(1.0 - minX, maxX - minX)
        let height = min(1.0 - minY, maxY - minY)
        guard width > 1e-4, height > 1e-4 else { return nil }
        return .box(x: Double(minX), y: Double(minY), width: Double(width), height: Double(height))
    }

    /// Returns the index of the smallest detected object box containing `normalizedPoint` (top-left `[0, 1]^2`),
    /// breaking ties by higher confidence then earlier index.
    private static func hitTestObjectIndex(
        at normalizedPoint: CGPoint,
        in objects: [DetectedObject]
    ) -> Int? {
        let x = Double(normalizedPoint.x)
        let y = Double(normalizedPoint.y)
        var bestIndex: Int?
        var bestArea = Double.infinity
        var bestConfidence = -Double.infinity
        for (index, object) in objects.enumerated() {
            let box = object.bounds
            guard box.isValid,
                  x >= box.minX, x <= box.maxX,
                  y >= box.minY, y <= box.maxY else { continue }
            let area = box.area
            if area < bestArea - 1e-12
                || (abs(area - bestArea) <= 1e-12 && object.confidence > bestConfidence) {
                bestIndex = index
                bestArea = area
                bestConfidence = object.confidence
            }
        }
        return bestIndex
    }

    // MARK: - Drawing

    private func drawObjectBoxes(
        _ objects: [DetectedObject],
        boundIndex: Int?,
        hoveredIndex: Int?,
        standaloneBoundKeyframe: ObjectKeyframe?,
        standaloneBoundLabel: String?,
        dimmed: Bool,
        in canvas: inout GraphicsContext,
        canvasSize: CGSize,
        mapping: Workspace.SmartMaskViewportMapping
    ) {
        // Draw normal boxes first, then bound box, then hovered box last so emphasis stays legible on overlap.
        for (index, object) in objects.enumerated() {
            if index == boundIndex || index == hoveredIndex { continue }
            let pct = Int((object.confidence * 100).rounded())
            drawObjectBox(
                object.bounds,
                label: "\(object.label) · \(pct)%",
                isBound: false,
                isHovered: false,
                dimmed: dimmed,
                in: &canvas,
                canvasSize: canvasSize,
                mapping: mapping
            )
        }

        if let boundIndex, objects.indices.contains(boundIndex), boundIndex != hoveredIndex {
            let object = objects[boundIndex]
            let pct = Int((object.confidence * 100).rounded())
            drawObjectBox(
                object.bounds,
                label: "\(object.label) · \(pct)%",
                isBound: true,
                isHovered: false,
                dimmed: dimmed,
                in: &canvas,
                canvasSize: canvasSize,
                mapping: mapping
            )
        } else if let keyframe = standaloneBoundKeyframe {
            drawObjectBox(
                keyframe.bounds,
                label: standaloneBoundLabel ?? "Object",
                isBound: true,
                isHovered: false,
                dimmed: false,
                in: &canvas,
                canvasSize: canvasSize,
                mapping: mapping
            )
        }

        if let hoveredIndex, objects.indices.contains(hoveredIndex) {
            let object = objects[hoveredIndex]
            let pct = Int((object.confidence * 100).rounded())
            drawObjectBox(
                object.bounds,
                label: "\(object.label) · \(pct)%",
                isBound: boundIndex == hoveredIndex,
                isHovered: true,
                dimmed: false,
                in: &canvas,
                canvasSize: canvasSize,
                mapping: mapping
            )
        }
    }

    private func drawObjectBox(
        _ box: ObjectBox,
        label: String,
        isBound: Bool,
        isHovered: Bool,
        dimmed: Bool,
        in canvas: inout GraphicsContext,
        canvasSize: CGSize,
        mapping: Workspace.SmartMaskViewportMapping
    ) {
        let corners = [
            Self.promptPointToViewport(x: box.x, y: box.y, mapping: mapping),
            Self.promptPointToViewport(x: box.x + box.width, y: box.y, mapping: mapping),
            Self.promptPointToViewport(x: box.x + box.width, y: box.y + box.height, mapping: mapping),
            Self.promptPointToViewport(x: box.x, y: box.y + box.height, mapping: mapping),
        ].compactMap { $0 }
        guard corners.count == 4 else { return }

        var path = Path()
        path.move(to: corners[0])
        for corner in corners.dropFirst() { path.addLine(to: corner) }
        path.closeSubpath()

        let fillColor: Color
        let strokeColor: Color
        let haloWidth: CGFloat
        let strokeWidth: CGFloat
        if isBound {
            fillColor = LuttyTheme.accent.opacity(isHovered ? 0.16 : (dimmed ? 0.04 : 0.08))
            strokeColor = LuttyTheme.accent.opacity(dimmed ? 0.55 : 1.0)
            haloWidth = isHovered ? 4.5 : 3.5
            strokeWidth = isHovered ? 2.5 : 2.0
        } else if isHovered {
            fillColor = Color.cyan.opacity(0.14)
            strokeColor = Color.cyan
            haloWidth = 4.0
            strokeWidth = 2.5
        } else {
            fillColor = Color.white.opacity(dimmed ? 0.02 : 0.05)
            strokeColor = Color.white.opacity(dimmed ? 0.35 : 0.85)
            haloWidth = 3.0
            strokeWidth = 1.5
        }

        canvas.fill(path, with: .color(fillColor))
        canvas.stroke(path, with: .color(.black.opacity(dimmed ? 0.35 : 0.78)), lineWidth: haloWidth)
        canvas.stroke(path, with: .color(strokeColor), lineWidth: strokeWidth)

        let minX = corners.map(\.x).min() ?? 0
        let minY = corners.map(\.y).min() ?? 0
        let resolvedText = canvas.resolve(
            Text(label)
                .font(LuttyTheme.captionFont.weight((isBound || isHovered) ? .semibold : .medium))
                .foregroundStyle((isBound || isHovered) ? Color.black : Color.white)
        )
        let maxTextWidth = max(60, canvasSize.width - 16)
        let textSize = resolvedText.measure(in: CGSize(width: maxTextWidth, height: 24))
        let padX: CGFloat = 6
        let padY: CGFloat = 2
        let pillSize = CGSize(width: textSize.width + padX * 2, height: textSize.height + padY * 2)
        let pillX = min(max(4, minX), max(4, canvasSize.width - pillSize.width - 4))
        let aboveY = minY - pillSize.height - 3
        let pillY = aboveY >= 4
            ? aboveY
            : min(max(4, minY + 4), max(4, canvasSize.height - pillSize.height - 4))
        let pillRect = CGRect(origin: CGPoint(x: pillX, y: pillY), size: pillSize)
        let pillPath = Path(roundedRect: pillRect, cornerRadius: LuttyTheme.badgeCornerRadius)
        let pillFill: Color = if isBound {
            LuttyTheme.accent.opacity(dimmed ? 0.5 : 0.95)
        } else if isHovered {
            Color.cyan.opacity(0.95)
        } else {
            Color.black.opacity(dimmed ? 0.45 : 0.78)
        }
        canvas.fill(pillPath, with: .color(pillFill))
        if !isBound && !isHovered {
            canvas.stroke(pillPath, with: .color(.white.opacity(dimmed ? 0.25 : 0.35)), lineWidth: 0.75)
        }
        canvas.draw(resolvedText, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
    }

    private func objectAccessibilitySummary(objects: [DetectedObject], boundLabel: String?) -> String {
        let noun = objects.count == 1 ? "object" : "objects"
        var summary = "\(objects.count) \(noun) detected"
        if let boundLabel, !boundLabel.isEmpty {
            summary += ", bound to \(boundLabel)"
        }
        return summary
    }

    private func drawPrompts(
        _ prompts: [SmartMaskPrompt],
        in canvas: inout GraphicsContext,
        mapping: Workspace.SmartMaskViewportMapping
    ) {
        for prompt in prompts {
            switch prompt.kind {
            case let .box(x, y, width, height):
                let corners = [
                    Self.promptPointToViewport(x: x, y: y, mapping: mapping),
                    Self.promptPointToViewport(x: x + width, y: y, mapping: mapping),
                    Self.promptPointToViewport(x: x + width, y: y + height, mapping: mapping),
                    Self.promptPointToViewport(x: x, y: y + height, mapping: mapping),
                ].compactMap { $0 }
                guard corners.count == 4 else { continue }
                var path = Path()
                path.move(to: corners[0])
                for corner in corners.dropFirst() { path.addLine(to: corner) }
                path.closeSubpath()
                canvas.fill(path, with: .color(.cyan.opacity(0.06)))
                canvas.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 3)
                canvas.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))

            case let .point(x, y, positive):
                guard let center = Self.promptPointToViewport(x: x, y: y, mapping: mapping) else { continue }
                drawPin(at: center, positive: positive, in: &canvas)
            }
        }
    }

    private func drawPin(at center: CGPoint, positive: Bool, in canvas: inout GraphicsContext) {
        let r = Self.pinDiameter * 0.5
        let circleRect = CGRect(x: center.x - r, y: center.y - r, width: Self.pinDiameter, height: Self.pinDiameter)
        let circle = Path(ellipseIn: circleRect)
        let fill: Color = positive ? .cyan : LuttyTheme.warning
        canvas.fill(circle, with: .color(fill))
        canvas.stroke(circle, with: .color(.black.opacity(0.85)), lineWidth: 1.5)

        var glyph = Path()
        let arm: CGFloat = 3.5
        glyph.move(to: CGPoint(x: center.x - arm, y: center.y))
        glyph.addLine(to: CGPoint(x: center.x + arm, y: center.y))
        if positive {
            glyph.move(to: CGPoint(x: center.x, y: center.y - arm))
            glyph.addLine(to: CGPoint(x: center.x, y: center.y + arm))
        }
        canvas.stroke(glyph, with: .color(.black.opacity(0.9)),
                      style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    private func drawDragBox(_ rect: CGRect, in canvas: inout GraphicsContext, blocked: Bool) {
        let path = Path(rect)
        let color: Color = blocked ? LuttyTheme.warning : .cyan
        canvas.fill(path, with: .color(color.opacity(0.08)))
        canvas.stroke(path, with: .color(.black.opacity(0.75)), lineWidth: 3)
        canvas.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
    }

    private func promptAccessibilitySummary(_ prompts: [SmartMaskPrompt], atLimit: Bool) -> String {
        if prompts.isEmpty {
            return "No prompts placed. Click to add an object."
        }
        var summary = "\(prompts.count) prompt" + (prompts.count == 1 ? "" : "s")
        if atLimit { summary += ", limit reached" }
        return summary
    }

    @MainActor
    private final class Interaction: ObservableObject {
        @Published var dragStart: CGPoint?
        @Published var dragCurrent: CGPoint?

        var isDragging: Bool { dragStart != nil }

        var activeBoxRect: CGRect? {
            guard let start = dragStart, let current = dragCurrent,
                  hypot(current.x - start.x, current.y - start.y) >= SmartMaskOverlay.boxDragThreshold else {
                return nil
            }
            return CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
        }

        func clearDrag() {
            dragStart = nil
            dragCurrent = nil
        }
    }
}
