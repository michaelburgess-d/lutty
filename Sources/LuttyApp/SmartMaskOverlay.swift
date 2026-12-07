import AppKit
import Combine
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
    @ObservedObject private var stabilisationSession: StabilisationSession
    @Environment(\.displayScale) private var displayScale
    @StateObject private var interaction = Interaction()
    @StateObject private var clickCoordinator = SmartMaskClickCoordinator()

    private static let boxDragThreshold: CGFloat = 8
    private static let pinDiameter: CGFloat = 16
    private static let pinHitRadius: CGFloat = 12
    private static let offFrameOpacity: Double = 0.35

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _models = ObservedObject(wrappedValue: workspace.models)
        _stabilisationSession = ObservedObject(wrappedValue: workspace.stabilisationSession)
    }

    var body: some View {
        let _ = stabilisationSession.solutionRevision
        let _ = interaction.redrawTick
        ZStack(alignment: .top) {
            if workspace.clickMaskOverlayActive, let layer = workspace.activeClickMaskLayer, let config = layer.smartMask {
                clickOverlay(for: layer, config: config)
            } else if workspace.objectMaskOverlayActive, let layer = workspace.activeObjectMaskLayer {
                objectOverlay(for: layer)
            }

            if workspace.page == .looks, let activeTrack = activeTrackingProgressBanner {
                trackingProgressPill(layerID: activeTrack.layerID, progress: activeTrack.progress)
            }
        }
        .onReceive(workspace.viewerRedraw) { _ in
            interaction.redrawTick &+= 1
        }
    }

    private var activeTrackingProgressBanner: (layerID: UUID, progress: SmartMaskTrackingProgress)? {
        if let selectedID = workspace.selectedStyleLayer,
           let progress = session.trackingProgress[selectedID] {
            return (selectedID, progress)
        }
        if let first = workspace.trackedObjectLayers.last(where: { session.trackingProgress[$0.id] != nil }),
           let progress = session.trackingProgress[first.id] {
            return (first.id, progress)
        }
        return nil
    }

    private func trackingProgressPill(layerID: UUID, progress: SmartMaskTrackingProgress) -> some View {
        let pctText: String = if let frac = progress.fraction, frac.isFinite {
            " \(Int((min(1, max(0, frac)) * 100).rounded()))%"
        } else {
            ""
        }
        return HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            Text("Tracking object across video\(pctText)")
                .font(LuttyTheme.secondaryFont.weight(.medium).monospacedDigit())
                .foregroundStyle(.white)
            Button("Cancel") {
                workspace.cancelSmartMaskTracking(layerID)
            }
            .font(LuttyTheme.captionFont.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.16), in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.78), in: Capsule())
        .overlay(Capsule().strokeBorder(LuttyTheme.accent.opacity(0.85), lineWidth: 1))
        .padding(.top, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracking object across video\(pctText)")
    }

    @ViewBuilder
    private func clickOverlay(for layer: StyleLayerDecision, config: SmartMaskConfig) -> some View {
        let isEditing = workspace.clickMaskEditing
        let inputMode = workspace.clickInputMode
        let tokens = config.promptTokenCount
        let atPointLimit = tokens + 1 > SmartMaskPrompt.maximumTokens
        let atBoxLimit = tokens + 2 > SmartMaskPrompt.maximumTokens
        let showDimmedPassive = !isEditing && !config.prompts.isEmpty && workspace.viewerMaskOverlay != nil

        if isEditing || showDimmedPassive {
            GeometryReader { proxy in
                let mapping = workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                ZStack(alignment: .top) {
                    let canvasView = Canvas { canvas, _ in
                        guard let mapping else { return }
                        if !isEditing {
                            var passiveCanvas = canvas
                            passiveCanvas.opacity = 0.30
                            drawPrompts(config.prompts, config: config, in: &passiveCanvas, mapping: mapping, interactive: false)
                            return
                        }
                        drawPrompts(config.prompts, config: config, in: &canvas, mapping: mapping, interactive: true)
                        if let dragRect = interaction.activeBoxRect {
                            drawDragBox(dragRect, in: &canvas, blocked: atBoxLimit)
                        }
                        if case let .smartBrush(positive) = interaction.dragMode,
                           !interaction.smartBrushViewportPoints.isEmpty {
                            drawSmartBrushTrail(
                                interaction.smartBrushViewportPoints,
                                positive: positive,
                                in: &canvas
                            )
                        }
                        if !interaction.isDragging,
                           interaction.hoveredPromptID == nil,
                           let hover = interaction.hoverLocation {
                            drawHoverReticle(
                                at: hover,
                                positive: !interaction.optionHeld,
                                isSmartBrush: inputMode == .smartBrush,
                                in: &canvas
                            )
                        }
                    }

                    if isEditing {
                        let hoveredPin: SmartMaskPrompt? = interaction.hoveredPromptID.flatMap { id in
                            config.prompts.first { $0.id == id }
                        }
                        canvasView
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    interaction.latestViewSize = proxy.size
                                    interaction.hoverLocation = location
                                    guard !interaction.isDragging else { return }
                                    let hitPin = mapping.flatMap {
                                        Self.hitTestPointPrompt(at: location, in: config.prompts, mapping: $0)
                                    }
                                    if interaction.hoveredPromptID != hitPin?.id {
                                        interaction.hoveredPromptID = hitPin?.id
                                    }
                                    if inputMode == .smartBrush || hitPin != nil {
                                        workspace.clearClickHoverPreview()
                                        return
                                    }
                                    guard !atPointLimit, let mapping,
                                          let normalized = Self.viewportToPromptPoint(location, mapping: mapping) else {
                                        workspace.clearClickHoverPreview()
                                        return
                                    }
                                    workspace.updateClickHoverPreview(
                                        normalizedPoint: normalized,
                                        positive: !interaction.optionHeld
                                    )
                                case .ended:
                                    interaction.hoverLocation = nil
                                    interaction.hoveredPromptID = nil
                                    workspace.clearClickHoverPreview()
                                }
                            }
                            .gesture(
                                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                    .onChanged { value in
                                        interaction.hoverLocation = value.location
                                        if interaction.dragMode == .none {
                                            interaction.dragStart = value.startLocation
                                            interaction.dragCurrent = value.location
                                            if inputMode == .smartBrush {
                                                let positive = !NSEvent.modifierFlags.contains(.option)
                                                interaction.dragMode = .smartBrush(positive: positive)
                                                interaction.smartBrushViewportPoints = [value.startLocation]
                                                workspace.clearClickHoverPreview()
                                            } else if let mapping,
                                                      let pin = Self.hitTestPointPrompt(
                                                          at: value.startLocation,
                                                          in: config.prompts,
                                                          mapping: mapping
                                                      ) {
                                                interaction.dragMode = .movePin(id: pin.id)
                                                interaction.hoveredPromptID = pin.id
                                                interaction.draggingPinLocation = value.location
                                                workspace.clearClickHoverPreview()
                                            } else {
                                                interaction.dragMode = .pointOrBox
                                            }
                                        } else {
                                            interaction.dragCurrent = value.location
                                        }

                                        switch interaction.dragMode {
                                        case .movePin:
                                            interaction.draggingPinLocation = value.location
                                        case .smartBrush:
                                            if let last = interaction.smartBrushViewportPoints.last {
                                                let dx = value.location.x - last.x
                                                let dy = value.location.y - last.y
                                                if dx * dx + dy * dy >= 4 {
                                                    interaction.smartBrushViewportPoints.append(value.location)
                                                }
                                            } else {
                                                interaction.smartBrushViewportPoints.append(value.location)
                                            }
                                        case .pointOrBox:
                                            if interaction.activeBoxRect != nil {
                                                workspace.clearClickHoverPreview()
                                            }
                                        case .none:
                                            break
                                        }
                                    }
                                    .onEnded { value in
                                        let start = interaction.dragStart ?? value.startLocation
                                        let end = value.location
                                        let mode = interaction.dragMode
                                        let scribblePoints = interaction.smartBrushViewportPoints
                                        interaction.clearDrag()
                                        let dist = hypot(end.x - start.x, end.y - start.y)
                                        let clickCount = NSApp.currentEvent?.clickCount ?? 1
                                        let liveMapping = workspace.smartMaskTransformStack(
                                            in: proxy.size,
                                            displayScale: displayScale
                                        )

                                        switch mode {
                                        case .movePin(let pinID):
                                            if dist >= 2 {
                                                clickCoordinator.cancel()
                                                guard let liveMapping,
                                                      let normalized = Self.viewportToPromptPoint(end, mapping: liveMapping) else {
                                                    return
                                                }
                                                workspace.moveSmartMaskPrompt(id: pinID, to: normalized, in: layer.id)
                                            } else if clickCount >= 2 {
                                                clickCoordinator.cancel()
                                                workspace.openInspectorSection("styles.objectTracking")
                                            } else if NSEvent.modifierFlags.contains(.option) {
                                                clickCoordinator.cancel()
                                                workspace.toggleSmartMaskPromptPolarity(id: pinID, in: layer.id)
                                            }

                                        case .smartBrush(let positive):
                                            if dist < 4 && clickCount >= 2 {
                                                clickCoordinator.cancel()
                                                workspace.openInspectorSection("styles.objectTracking")
                                                return
                                            }
                                            clickCoordinator.cancel()
                                            guard let liveMapping else { return }
                                            var pts = scribblePoints
                                            if let last = pts.last {
                                                if hypot(end.x - last.x, end.y - last.y) >= 1 {
                                                    pts.append(end)
                                                }
                                            } else {
                                                pts = [end]
                                            }
                                            let normalized = pts.compactMap {
                                                Self.viewportToPromptPoint($0, mapping: liveMapping)
                                            }
                                            if !normalized.isEmpty {
                                                workspace.commitSmartBrushStroke(
                                                    normalizedPoints: normalized,
                                                    positive: positive,
                                                    to: layer.id
                                                )
                                            }

                                        case .pointOrBox, .none:
                                            if dist >= Self.boxDragThreshold {
                                                clickCoordinator.cancel()
                                                guard !atBoxLimit, let liveMapping else { return }
                                                if let box = Self.viewportRectToPromptBox(
                                                    from: start,
                                                    to: end,
                                                    mapping: liveMapping
                                                ) {
                                                    workspace.addSmartMaskPrompt(box, to: layer.id)
                                                }
                                            } else {
                                                let exclude = NSEvent.modifierFlags.contains(.option)
                                                let layerID = layer.id
                                                let promptPoint: CGPoint? = atPointLimit
                                                    ? nil
                                                    : liveMapping.flatMap { Self.viewportToPromptPoint(end, mapping: $0) }
                                                clickCoordinator.handleClick(
                                                    at: end,
                                                    clickCount: clickCount,
                                                    onSingleClick: promptPoint.map { pt in
                                                        {
                                                            guard workspace.clickMaskOverlayActive,
                                                                  workspace.clickMaskEditing else { return }
                                                            workspace.addSmartMaskPrompt(
                                                                .point(x: Double(pt.x), y: Double(pt.y), positive: !exclude),
                                                                to: layerID
                                                            )
                                                        }
                                                    },
                                                    onDoubleClick: {
                                                        workspace.openInspectorSection("styles.objectTracking")
                                                    }
                                                )
                                            }
                                        }
                                    }
                            )
                            .contextMenu {
                                if let pin = hoveredPin, case let .point(_, _, positive) = pin.kind {
                                    Button(positive ? "Switch to Exclude" : "Switch to Include") {
                                        workspace.toggleSmartMaskPromptPolarity(id: pin.id, in: layer.id)
                                    }
                                    Button("Remove Point", role: .destructive) {
                                        workspace.removeSmartMaskPrompt(id: pin.id, from: layer.id)
                                    }
                                    Divider()
                                }
                                StyleMaskQuickActionsMenu(workspace: workspace, layer: layer)
                            }
                            .help(clickOverlayHelpText(
                                inputMode: inputMode,
                                atPointLimit: atPointLimit,
                                hoveredPin: hoveredPin
                            ))
                            .accessibilityLabel("Click mask selection overlay")
                            .accessibilityValue(promptAccessibilitySummary(config.prompts, atLimit: atPointLimit))

                        if atPointLimit && inputMode == .pointOrBox {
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
                        } else if session.trackingProgress[layer.id] == nil {
                            let pillText: String = if config.prompts.isEmpty {
                                workspace.isVideo
                                    ? "Click an object to isolate & auto-track · Then pick any style"
                                    : "Click an object to isolate · Then pick any style"
                            } else if layer.styleKey == nil && !layer.isAdjustmentLayer {
                                "Object selected · Pick a style in Object Tracking (or Style Library)"
                            } else {
                                "Click to refine, ⌥-click to exclude · Esc when done"
                            }
                            Text(pillText)
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.black.opacity(0.72), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.75), lineWidth: 1))
                                .padding(.top, 10)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    } else {
                        canvasView
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onAppear {
                    interaction.latestViewSize = proxy.size
                    if isEditing {
                        startClickModifierMonitoring()
                    }
                }
                .onChange(of: proxy.size) { _, nextSize in
                    interaction.latestViewSize = nextSize
                }
                .onChange(of: workspace.clickMaskEditing) { _, editing in
                    interaction.latestViewSize = proxy.size
                    if editing {
                        startClickModifierMonitoring()
                    } else {
                        interaction.stopModifierMonitoring()
                        clickCoordinator.cancel()
                        interaction.clearAll()
                        workspace.clearClickHoverPreview()
                    }
                }
                .onChange(of: workspace.clickInputMode) { _, mode in
                    interaction.clearDrag()
                    if mode == .smartBrush {
                        workspace.clearClickHoverPreview()
                    }
                }
            }
            .onDisappear {
                interaction.stopModifierMonitoring()
                clickCoordinator.cancel()
                interaction.clearAll()
                workspace.clearClickHoverPreview()
            }
        }
    }

    private func startClickModifierMonitoring() {
        let scale = displayScale
        interaction.startModifierMonitoring { [weak workspace, weak interaction] optionHeld in
            guard let workspace, let interaction,
                  workspace.clickMaskOverlayActive,
                  workspace.clickMaskEditing,
                  workspace.clickInputMode == .pointOrBox,
                  !interaction.isDragging,
                  interaction.hoveredPromptID == nil,
                  let config = workspace.activeClickMaskLayer?.smartMask,
                  config.promptTokenCount + 1 <= SmartMaskPrompt.maximumTokens,
                  let hover = interaction.hoverLocation,
                  interaction.latestViewSize.width > 0, interaction.latestViewSize.height > 0,
                  let liveMapping = workspace.smartMaskTransformStack(
                      in: interaction.latestViewSize,
                      displayScale: scale
                  ),
                  let normalized = Self.viewportToPromptPoint(hover, mapping: liveMapping) else {
                return
            }
            workspace.updateClickHoverPreview(normalizedPoint: normalized, positive: !optionHeld)
        }
    }

    private func clickOverlayHelpText(
        inputMode: SmartMaskClickInputMode,
        atPointLimit: Bool,
        hoveredPin: SmartMaskPrompt?
    ) -> String {
        if hoveredPin != nil {
            return "Drag point to reposition, ⌥-click or right-click to switch Include/Exclude or remove."
        }
        if inputMode == .smartBrush {
            return "Drag to scribble an area to include, or hold ⌥ and drag to exclude. Double-click to open Mask settings."
        }
        if atPointLimit {
            return "Prompt limit reached (\(SmartMaskPrompt.maximumTokens)/\(SmartMaskPrompt.maximumTokens)). Drag or right-click existing pins, or undo/clear points. Double-click to open Mask settings."
        }
        return "Click to add an object, ⌥-click to exclude, drag a box, drag a pin to move it, or double-click to open Mask settings."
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

        var mapped: [CGPoint] = []
        mapped.reserveCapacity(32)
        let edgeSamples = 8
        // Sample all 4 boundary edges (8 points per side, including corners) so rotated, straightened,
        // or perspective-warped drag boxes never silently drop or truncate.
        for i in 0..<edgeSamples {
            let t = CGFloat(i) / CGFloat(edgeSamples)
            let edgePoints = [
                CGPoint(x: clipped.minX + clipped.width * t, y: clipped.minY),
                CGPoint(x: clipped.maxX, y: clipped.minY + clipped.height * t),
                CGPoint(x: clipped.maxX - clipped.width * t, y: clipped.maxY),
                CGPoint(x: clipped.minX, y: clipped.maxY - clipped.height * t),
            ]
            for pt in edgePoints {
                if let norm = viewportToPromptPoint(pt, mapping: mapping) {
                    mapped.append(norm)
                }
            }
        }
        // Interior grid fallback when rotated/perspective boundaries fall outside the valid source quad.
        if mapped.count < 4 {
            let gridSteps = 5
            for gy in 1...gridSteps {
                let fy = CGFloat(gy) / CGFloat(gridSteps + 1)
                for gx in 1...gridSteps {
                    let fx = CGFloat(gx) / CGFloat(gridSteps + 1)
                    let pt = CGPoint(
                        x: clipped.minX + clipped.width * fx,
                        y: clipped.minY + clipped.height * fy
                    )
                    if let norm = viewportToPromptPoint(pt, mapping: mapping) {
                        mapped.append(norm)
                    }
                }
            }
        }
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

    /// Hit-tests existing point prompts within `pinHitRadius` (`12 pt`), returning the closest pin.
    private static func hitTestPointPrompt(
        at viewPoint: CGPoint,
        in prompts: [SmartMaskPrompt],
        mapping: Workspace.SmartMaskViewportMapping
    ) -> SmartMaskPrompt? {
        var best: SmartMaskPrompt?
        var bestDist = pinHitRadius
        for prompt in prompts {
            guard case let .point(x, y, _) = prompt.kind,
                  let center = promptPointToViewport(x: x, y: y, mapping: mapping) else { continue }
            let dist = hypot(viewPoint.x - center.x, viewPoint.y - center.y)
            if dist <= bestDist {
                bestDist = dist
                best = prompt
            }
        }
        return best
    }

    private func isPromptOffFrame(_ prompt: SmartMaskPrompt, config: SmartMaskConfig) -> Bool {
        guard workspace.isVideo,
              let currentSourceTime = workspace.currentSmartMaskSourceTime,
              let anchorTime = prompt.sourceTime ?? config.sourceTime,
              anchorTime.isFinite, currentSourceTime.isFinite else {
            return false
        }
        let frameDur: Double
        if let fd = workspace.sourceFrameDuration, fd.isNumeric, fd.seconds > 0 {
            frameDur = fd.seconds
        } else {
            frameDur = 1.0 / 30.0
        }
        return abs(currentSourceTime - anchorTime) > frameDur * 1.1
    }

    private func drawPrompts(
        _ prompts: [SmartMaskPrompt],
        config: SmartMaskConfig,
        in canvas: inout GraphicsContext,
        mapping: Workspace.SmartMaskViewportMapping,
        interactive: Bool
    ) {
        let draggingPinID: UUID? = if case let .movePin(id) = interaction.dragMode { id } else { nil }
        for prompt in prompts {
            let offFrame = isPromptOffFrame(prompt, config: config)
            var promptCanvas = canvas
            if offFrame {
                promptCanvas.opacity *= Self.offFrameOpacity
            }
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
                promptCanvas.fill(path, with: .color(.cyan.opacity(0.06)))
                promptCanvas.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 3)
                promptCanvas.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))

            case let .point(x, y, positive):
                let isDraggingThis = interactive && draggingPinID == prompt.id
                let isHoveredThis = interactive && interaction.hoveredPromptID == prompt.id
                let center: CGPoint?
                if isDraggingThis, let dragPos = interaction.draggingPinLocation {
                    center = dragPos
                } else {
                    center = Self.promptPointToViewport(x: x, y: y, mapping: mapping)
                }
                guard let center else { continue }
                drawPin(
                    at: center,
                    positive: positive,
                    isHovered: isHoveredThis,
                    isDragging: isDraggingThis,
                    in: &promptCanvas
                )
            }
        }
    }

    private func drawPin(
        at center: CGPoint,
        positive: Bool,
        isHovered: Bool,
        isDragging: Bool,
        in canvas: inout GraphicsContext
    ) {
        let emphasized = isHovered || isDragging
        let diameter = emphasized ? Self.pinDiameter + 2 : Self.pinDiameter
        let r = diameter * 0.5
        let circleRect = CGRect(x: center.x - r, y: center.y - r, width: diameter, height: diameter)
        let circle = Path(ellipseIn: circleRect)
        let fill: Color = positive ? .cyan : LuttyTheme.warning
        if emphasized {
            let haloRect = circleRect.insetBy(dx: -3, dy: -3)
            let halo = Path(ellipseIn: haloRect)
            canvas.stroke(halo, with: .color(.black.opacity(0.7)), lineWidth: 3.5)
            canvas.stroke(halo, with: .color(.white.opacity(isDragging ? 1.0 : 0.92)), lineWidth: 1.75)
        }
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

    private func drawHoverReticle(
        at center: CGPoint,
        positive: Bool,
        isSmartBrush: Bool,
        in canvas: inout GraphicsContext
    ) {
        let color: Color = positive ? .cyan : LuttyTheme.warning
        let radius: CGFloat = isSmartBrush ? 11 : 8
        let ringRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let ring = Path(ellipseIn: ringRect)
        if isSmartBrush {
            canvas.fill(ring, with: .color(color.opacity(0.14)))
        }
        canvas.stroke(ring, with: .color(.black.opacity(0.75)), lineWidth: 3)
        canvas.stroke(
            ring,
            with: .color(color),
            style: isSmartBrush ? StrokeStyle(lineWidth: 1.5, dash: [4, 3]) : StrokeStyle(lineWidth: 1.5)
        )

        var glyph = Path()
        let arm: CGFloat = 3.5
        glyph.move(to: CGPoint(x: center.x - arm, y: center.y))
        glyph.addLine(to: CGPoint(x: center.x + arm, y: center.y))
        if positive {
            glyph.move(to: CGPoint(x: center.x, y: center.y - arm))
            glyph.addLine(to: CGPoint(x: center.x, y: center.y + arm))
        }
        canvas.stroke(glyph, with: .color(.black.opacity(0.85)),
                      style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
        canvas.stroke(glyph, with: .color(color),
                      style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }

    private func drawSmartBrushTrail(
        _ points: [CGPoint],
        positive: Bool,
        in canvas: inout GraphicsContext
    ) {
        guard let first = points.first else { return }
        let color: Color = positive ? .cyan : LuttyTheme.warning
        if points.count == 1 {
            let r: CGFloat = 9
            let rect = CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2)
            canvas.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.32)))
            canvas.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(0.7)), lineWidth: 3)
            canvas.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: 1.75)
            return
        }
        var path = Path()
        path.addLines(points)
        canvas.stroke(
            path,
            with: .color(color.opacity(0.30)),
            style: StrokeStyle(lineWidth: 16, lineCap: .round, lineJoin: .round)
        )
        canvas.stroke(
            path,
            with: .color(.black.opacity(0.70)),
            style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
        )
        canvas.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
        )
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
        enum DragMode: Equatable {
            case none
            case pointOrBox
            case movePin(id: UUID)
            case smartBrush(positive: Bool)
        }

        @Published var dragStart: CGPoint?
        @Published var dragCurrent: CGPoint?
        @Published var dragMode: DragMode = .none
        @Published var draggingPinLocation: CGPoint?
        @Published var smartBrushViewportPoints: [CGPoint] = []
        @Published var hoveredPromptID: UUID?
        @Published var hoverLocation: CGPoint?
        @Published var optionHeld: Bool = NSEvent.modifierFlags.contains(.option)
        @Published var redrawTick: UInt64 = 0
        var latestViewSize: CGSize = .zero

        private var flagsMonitor: Any?

        var isDragging: Bool { dragMode != .none }

        var activeBoxRect: CGRect? {
            guard dragMode == .pointOrBox,
                  let start = dragStart, let current = dragCurrent,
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

        func startModifierMonitoring(onOptionChange: @escaping @MainActor (Bool) -> Void) {
            stopModifierMonitoring()
            optionHeld = NSEvent.modifierFlags.contains(.option)
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = event.modifierFlags.contains(.option)
                    if self.optionHeld != next {
                        self.optionHeld = next
                        onOptionChange(next)
                    }
                }
                return event
            }
        }

        func stopModifierMonitoring() {
            if let flagsMonitor {
                NSEvent.removeMonitor(flagsMonitor)
                self.flagsMonitor = nil
            }
        }

        func clearDrag() {
            dragStart = nil
            dragCurrent = nil
            dragMode = .none
            draggingPinLocation = nil
            smartBrushViewportPoints.removeAll(keepingCapacity: true)
        }

        func clearAll() {
            clearDrag()
            hoveredPromptID = nil
            hoverLocation = nil
        }
    }
}
