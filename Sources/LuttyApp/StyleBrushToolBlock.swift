import CoreGraphics
import LuttyCore
import SwiftUI

/// `32×18` white-on-black matte thumbnail for a masked layer row and the `Selection & Motion` header (`UX-057`).
/// Clicking selects the layer and shows the mask overlay. Pure viewer/inspector chrome — never enters export.
struct StyleMaskThumbnailView: View {
    let layer: StyleLayerDecision
    var smartMatte: CGImage? = nil
    var onTap: (() -> Void)? = nil

    var body: some View {
        let preview = ZStack {
            Color.black
            if layer.mask.usesBrush {
                brushMatteCanvas
            } else if layer.mask == .smart, let smartMatte {
                Image(decorative: smartMatte, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 32, height: 18)
                    .clipped()
                    .colorInvertIf(layer.maskInverted)
            } else {
                Image(systemName: layer.smartMask?.kind == .depth ? "square.3.layers.3d" : "circle.dashed")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .frame(width: 32, height: 18)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(LuttyTheme.divider, lineWidth: 1)
        }

        if let onTap {
            Button(action: onTap) { preview }
                .buttonStyle(.plain)
                .accessibilityLabel("Show mask overlay for \(layer.name)")
                .optionTooltip("Mask Thumbnail", detail: "Shows the mask overlay for \(layer.name) on the preview.")
        } else {
            preview.accessibilityHidden(true)
        }
    }

    private var brushMatteCanvas: some View {
        Canvas { canvas, size in
            let inverted = layer.mask == .inverseBrush
            if inverted {
                canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            }
            let minSide = min(size.width, size.height)
            for stroke in layer.strokes where !stroke.points.isEmpty {
                let removes = stroke.erases != inverted
                let fill: Color = removes ? .black : .white
                let radius = max(1.2, stroke.radius * minSide)
                for pt in stroke.points {
                    let center = CGPoint(x: pt.x * size.width, y: (1 - pt.y) * size.height)
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    canvas.fill(Path(ellipseIn: rect), with: .color(fill))
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func colorInvertIf(_ condition: Bool) -> some View {
        if condition {
            self.colorInvert()
        } else {
            self
        }
    }
}

/// Shared brush tool block used by Brush masks and Smart Mask brush refinement (`Plan 107`).
/// Unites freehand brush painting with the `Snap to Edges` toggle (replacing legacy `Sticky Object` mode).
struct StyleBrushToolBlock: View {
    enum Mode {
        case brushMask
        case smartRefinement
    }

    let layer: StyleLayerDecision
    @Binding var layers: [StyleLayerDecision]
    @Binding var brush: StyleBrushSettings
    let mode: Mode
    var onFillMask: ((UUID) -> Void)? = nil
    var onClearMask: ((UUID) -> Void)? = nil
    var onDuplicateInverted: ((UUID) -> Void)? = nil
    var onOpenBrushSettings: (() -> Void)? = nil
    var onStickyModeChanged: ((Bool) -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if mode == .brushMask, layer.isAdjustmentLayer,
               !layer.hasEffectiveAdjustments, layer.strokes.isEmpty {
                LuttyRowNote("Paint your area (shown in Ruby), then adjust sliders below—or start with Fill to adjust first.")
            }

            quickRefineActionRow

            if brush.enabled {
                paintingControls
            } else if mode == .brushMask {
                LuttyFlowLayout(spacing: 5, rowSpacing: 6) {
                    if !layer.strokes.isEmpty {
                        undoStrokeButton
                    }
                    fillButton
                    clearButton
                    moreMenu
                }
            } else if !layer.strokes.isEmpty {
                LuttyFlowLayout(spacing: 5, rowSpacing: 6) {
                    undoStrokeButton
                    clearButton
                }
            }

            if mode == .smartRefinement, brush.enabled, workspace.isVideo {
                LuttyRowNote("Refinement strokes stay fixed in the frame.")
            }
        }
        .onChange(of: brush.stickyObject) { _, isSticky in
            onStickyModeChanged?(isSticky)
        }
    }

    // MARK: - Quick Refine Actions (+ Add / − Subtract)

    private var paintAvailability: ActionAvailability {
        ActionAvailability.when(
            layer.enabled && (layer.hasActiveContent || layer.mask == .smart),
            item: "Paint on Picture",
            requirement: !layer.enabled ? "show this mask first" : "choose a style or move an adjustment slider first"
        )
    }

    private var quickRefineActionRow: some View {
        HStack(spacing: 6) {
            Button {
                brush.erases = false
                if !brush.enabled {
                    workspace.beginBrushing(fresh: false, erases: false)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Add")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: brush.enabled && !brush.erases))
            .disabled(paintAvailability.isDisabled)
            .accessibilityLabel("Add to mask with brush")
            .optionTooltip(
                "+ Add",
                detail: paintAvailability.tooltip(whenEnabled: "Paints to add areas to this mask. Strokes undo one at a time."),
                action: .toggleBrush
            )

            Button {
                brush.erases = true
                if !brush.enabled {
                    workspace.beginBrushing(fresh: false, erases: true)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "minus")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Subtract")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: brush.enabled && brush.erases))
            .disabled(paintAvailability.isDisabled)
            .accessibilityLabel("Subtract from mask with brush")
            .optionTooltip(
                "− Subtract",
                detail: paintAvailability.tooltip(whenEnabled: "Erases areas out of this mask. Strokes undo one at a time.")
            )

            if brush.enabled {
                Button("Stop") {
                    workspace.endBrushing()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle(compact: true))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Stop brushing")
                .optionTooltip("Stop Brushing", detail: "Exits brush painting mode while keeping your painted strokes.")
            }
        }
    }

    // MARK: - Painting Controls

    private var snapToEdgesBinding: Binding<Bool> {
        Binding(
            get: { brush.stickyObject },
            set: { snap in
                brush.stickyObject = snap
                if snap, !brush.enabled, !paintAvailability.isDisabled {
                    brush.erases = false
                    brush.enabled = true
                }
            }
        )
    }

    private var paintingControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle("Snap to Edges", isOn: snapToEdgesBinding)
                .font(LuttyTheme.secondaryFont)
                .disabled(paintAvailability.isDisabled)
                .accessibilityLabel("Snap brush strokes to object edges")
                .optionTooltip(
                    "Snap to Edges",
                    detail: "Treats your stroke as an object selection and snaps the mask cleanly to its edges."
                )
                .tutorialTarget(.maskSticky)

            LuttyInlineSliderRow(
                title: "Size",
                value: $brush.diameter,
                range: StyleBrushSettings.diameterRange,
                resetTo: settings.brushDefaults.size,
                readout: { $0.formatted(.percent.precision(.fractionLength(0...1))) },
                isAtDefault: { abs($0 - settings.brushDefaults.size) < 1e-9 },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Brush Size",
                undoable: false
            )
            .optionTooltip("Brush Size", detail: "Brush diameter as a percentage of the picture's shorter side. Press \(smallerBrushKey) or \(largerBrushKey) to resize.")

            LuttyInlineSliderRow(
                title: "Hardness",
                value: $brush.hardness,
                range: StyleBrushDefaults.hardnessRange,
                resetTo: settings.brushDefaults.hardness,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                isAtDefault: { abs($0 - settings.brushDefaults.hardness) < 1e-9 },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Brush Hardness",
                undoable: false
            )
            .optionTooltip("Brush Hardness", detail: "Percentage of the brush radius that stays solid before its edge softens.")

            LuttyInlineSliderRow(
                title: "Feather",
                value: $brush.feather,
                range: StyleBrushDefaults.featherRange,
                resetTo: settings.brushDefaults.feather,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                isAtDefault: { abs($0 - settings.brushDefaults.feather) < 1e-9 },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Brush Feather",
                undoable: false
            )
            .optionTooltip("Brush Feather", detail: "Extends new strokes past the brush radius with a soft falloff.")

            LuttyFlowLayout(spacing: 5, rowSpacing: 6) {
                undoStrokeButton
                if mode == .brushMask && !brush.stickyObject {
                    fillButton
                }
                clearButton
                moreMenu
            }

            LuttyRowNote(brush.stickyObject ? snapModeNote : paintingExitNote)
        }
    }

    // MARK: - Action Buttons & Secondary Menu

    private var undoStrokeButton: some View {
        let availability = ActionAvailability.when(
            !layer.strokes.isEmpty,
            item: "Undo Stroke",
            requirement: "paint a stroke first"
        )
        return Button {
            workspace.undoLastBrushStroke(for: layer.id)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.uturn.backward")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .accessibilityHidden(true)
                Text("Undo Stroke")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: LuttyTheme.formControlHeight)
        }
        .buttonStyle(LuttyButtonStyle(compact: true))
        .disabled(availability.isDisabled)
        .accessibilityLabel("Undo Stroke")
        .optionTooltip(
            "Undo Stroke",
            detail: availability.tooltip(whenEnabled: "Removes the last brush stroke on this mask."),
            action: .undoStroke
        )
    }

    private var fillButton: some View {
        let availability = ActionAvailability.when(
            layer.enabled && layer.hasActiveContent,
            item: "Fill Mask",
            requirement: !layer.enabled ? "show this mask first" : "choose a style or move a slider first"
        )
        return Button {
            if let onFillMask {
                onFillMask(layer.id)
            } else {
                update(layer.id) {
                    $0.mask = .inverseBrush
                    $0.strokes.removeAll()
                }
                if layer.enabled && layer.hasActiveContent { brush.enabled = true }
            }
            brush.erases = true
        } label: {
            Text("Fill")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: LuttyTheme.formControlHeight)
        }
        .buttonStyle(LuttyButtonStyle(compact: true))
        .disabled(availability.isDisabled)
        .accessibilityLabel("Fill Mask")
        .optionTooltip(
            "Fill Mask",
            detail: availability.tooltip(whenEnabled: "Fills the whole frame with this mask and switches to Subtract so you can brush it out. ⌘Z restores it.")
        )
    }

    private var clearButton: some View {
        let canClear = mode == .smartRefinement
            ? !layer.strokes.isEmpty
            : (!layer.strokes.isEmpty || layer.mask == .inverseBrush)
        let title = mode == .smartRefinement ? "Clear Brush Strokes" : "Clear Mask"
        let availability = ActionAvailability.when(
            canClear,
            item: title,
            requirement: "no brush strokes yet"
        )
        return Button {
            if let onClearMask {
                onClearMask(layer.id)
            } else {
                update(layer.id) {
                    $0.strokes.removeAll()
                    if $0.mask == .inverseBrush { $0.mask = .brush }
                }
            }
        } label: {
            Text("Clear")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: LuttyTheme.formControlHeight)
        }
        .buttonStyle(LuttyButtonStyle(compact: true))
        .disabled(availability.isDisabled)
        .accessibilityLabel(title)
        .optionTooltip(
            title,
            detail: availability.tooltip(
                whenEnabled: mode == .smartRefinement
                    ? "Removes all brush refinement strokes from this mask. ⌘Z restores them."
                    : "Clears all brush strokes and resets this mask to empty. ⌘Z restores them."
            )
        )
    }

    private var moreMenu: some View {
        let defaults = settings.brushDefaults
        let matchesDefaults = abs(brush.diameter - defaults.size) < 1e-9
            && abs(brush.hardness - defaults.hardness) < 1e-9
            && abs(brush.feather - defaults.feather) < 1e-9
        let resetBrushAvailability = ActionAvailability.when(
            !matchesDefaults,
            item: "Reset Brush to Defaults",
            requirement: "already at your brush defaults"
        )

        return LuttyTitleMenu(
            "More",
            detail: "Resets brush defaults or opens Default Brush Settings.",
            accessibilityLabel: "More brush actions"
        ) {
            Button(resetBrushAvailability.inlineLabel("Reset Brush to Defaults")) {
                brush.apply(settings.brushDefaults)
            }
            .disabled(resetBrushAvailability.isDisabled)
            .help(resetBrushAvailability.menuHelpTag ?? "Return Size, Hardness and Feather to your Settings defaults.")

            Divider()

            Button("Default Brush Settings…") {
                onOpenBrushSettings?()
            }
            .disabled(onOpenBrushSettings == nil)
        }
        .fixedSize()
    }

    // MARK: - Helpers

    private var smallerBrushKey: String {
        settings.shortcuts.bindings(for: .smallerRetouchBrush).first?.display ?? "["
    }

    private var largerBrushKey: String {
        settings.shortcuts.bindings(for: .largerRetouchBrush).first?.display ?? "]"
    }

    private var snapModeNote: String {
        if brush.erases {
            return "Subtract marks areas to exclude from the snapped object. Esc stops."
        }
        return "Scribble over an object to snap the mask to its edges. Esc stops."
    }

    private var paintingExitNote: String {
        if let key = settings.shortcuts.bindings(for: .toggleBrush).first?.display {
            return "\(polarityNote) Stop, \(key) or Esc exits brush mode."
        }
        return "\(polarityNote) Stop or Esc exits brush mode."
    }

    private var polarityNote: String {
        brush.erases ? "Subtracting hides this mask." : "Adding reveals this mask."
    }

    private func update(_ id: UUID, transform: (inout StyleLayerDecision) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        transform(&layers[index])
    }
}

/// Level 2 **Selection & Motion** section (`id: "styles.mask"`, `Plan 107`).
/// Shows `Inside | Outside` invert toggle, kind-specific quick refine controls, compact `Edges…` popover,
/// `Mask Opposite` button, and ONE unified `Follow Motion` toggle with inline tracking status & recovery.
struct StyleMaskSection: View {
    let layer: StyleLayerDecision
    @Binding var layers: [StyleLayerDecision]
    @Binding var brush: StyleBrushSettings
    let smartMasks: SmartMaskRowContext
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onFillMask: ((UUID) -> Void)? = nil
    var onClearMask: ((UUID) -> Void)? = nil
    var onDuplicateInverted: ((UUID) -> Void)? = nil
    var onOpenBrushSettings: (() -> Void)? = nil
    var canResetMask: Bool = false
    var onResetMask: (() -> Void)? = nil

    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var depthSession: DepthSession
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var popoverState = EdgesPopoverState()

    @MainActor
    private final class EdgesPopoverState: ObservableObject {
        @Published var isPresented = false
    }

    init(
        layer: StyleLayerDecision,
        layers: Binding<[StyleLayerDecision]>,
        brush: Binding<StyleBrushSettings>,
        smartMasks: SmartMaskRowContext,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onFillMask: ((UUID) -> Void)? = nil,
        onClearMask: ((UUID) -> Void)? = nil,
        onDuplicateInverted: ((UUID) -> Void)? = nil,
        onOpenBrushSettings: (() -> Void)? = nil,
        canResetMask: Bool = false,
        onResetMask: (() -> Void)? = nil
    ) {
        self.layer = layer
        _layers = layers
        _brush = brush
        self.smartMasks = smartMasks
        self.onEditingChanged = onEditingChanged
        self.onFillMask = onFillMask
        self.onClearMask = onClearMask
        self.onDuplicateInverted = onDuplicateInverted
        self.onOpenBrushSettings = onOpenBrushSettings
        self.canResetMask = canResetMask
        self.onResetMask = onResetMask
        _session = ObservedObject(wrappedValue: smartMasks.session)
        _depthSession = ObservedObject(wrappedValue: smartMasks.depthSession)
    }

    private var sectionDetail: String? {
        var parts: [String] = []
        if let maskSummary { parts.append(maskSummary) }
        if workspace.isVideo, let trackText = workspace.localMaskTrackingStatusText(for: layer),
           trackText.hasPrefix("Tracking") || trackText.hasPrefix("Tracked") {
            parts.append(trackText)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var isCameraAuxiliary: Bool {
        layer.mask == .smart && (layer.smartMask?.kind.isCameraAuxiliary ?? false)
    }

    private var canFollowMotion: Bool {
        guard workspace.isVideo, !isCameraAuxiliary else { return false }
        if layer.mask.usesBrush {
            return !layer.strokes.isEmpty
        }
        if layer.mask == .smart, let config = layer.smartMask {
            if config.kind == .click { return !config.prompts.isEmpty }
            if config.kind == .object { return !(config.objectTrack?.keyframes.isEmpty ?? true) }
            return config.kind.isSupported
        }
        return false
    }

    var body: some View {
        LuttyDisclosure(
            "Selection & Motion",
            id: "styles.mask",
            systemImage: "circle.dashed",
            detail: sectionDetail
        ) {
            insideOutsideControl

            if layer.mask.usesBrush {
                StyleBrushToolBlock(
                    layer: layer,
                    layers: $layers,
                    brush: $brush,
                    mode: .brushMask,
                    onFillMask: onFillMask,
                    onClearMask: onClearMask,
                    onDuplicateInverted: onDuplicateInverted,
                    onOpenBrushSettings: onOpenBrushSettings,
                    onStickyModeChanged: { isSticky in
                        if !isSticky { smartMasks.cancelPendingSticky() }
                    }
                )
            } else {
                StyleLayerMaskRow(
                    layer: layer,
                    context: smartMasks,
                    onEditingChanged: onEditingChanged,
                    brushRefinementContent: {
                        StyleBrushToolBlock(
                            layer: layer,
                            layers: $layers,
                            brush: $brush,
                            mode: .smartRefinement,
                            onFillMask: onFillMask,
                            onClearMask: onClearMask,
                            onDuplicateInverted: onDuplicateInverted,
                            onOpenBrushSettings: onOpenBrushSettings,
                            onStickyModeChanged: { isSticky in
                                if !isSticky { smartMasks.cancelPendingSticky() }
                            }
                        )
                    }
                )
            }

            edgesAndOppositeRow

            if workspace.isVideo && !isCameraAuxiliary {
                LuttyDivider()
                followMotionBlock
            }
        }
        .accessory {
            if layer.mask != .whole {
                StyleMaskThumbnailView(
                    layer: layer,
                    smartMatte: smartMasks.matteThumbnail(layer.id),
                    onTap: { smartMasks.showMaskThumbnailOverlay(layer.id) }
                )
            }
        }
        .resetAction(
            title: "Reset Mask Refinement",
            detail: "Resets edge feather, expand, fine edges and refinement strokes. ⌘Z restores them.",
            disabled: !canResetMask || onResetMask == nil
        ) {
            onResetMask?()
        }
    }

    // MARK: - Inside | Outside

    private var insideOutsideControl: some View {
        let invertBinding = Binding<Bool>(
            get: { layer.maskInverted },
            set: { smartMasks.setInverted(layer.id, $0) }
        )
        return LuttySegments(
            title: "Mask side",
            selection: invertBinding,
            choices: [.init(false, "Inside"), .init(true, "Outside")],
            showsTitle: true,
            detail: { outside in
                outside
                    ? "Applies this mask's style and adjustments outside the selected area."
                    : "Applies this mask's style and adjustments inside the selected area."
            }
        )
        .optionTooltip(
            "Mask Side",
            detail: "Choose whether this mask affects Inside the selection or Outside (the background).",
            action: .invertMask
        )
    }

    // MARK: - Edges… Popover & Mask Opposite

    private var edgesAndOppositeRow: some View {
        let currentOverlay = smartMasks.overlay.wrappedValue
        let hasEdgeAdjustments: Bool = {
            guard let ref = layer.smartMask?.refinement else { return false }
            return ref.feather != 0 || ref.expand != 0 || ref.cleanBlack != 0 || ref.cleanWhite != 0 || ref.fineEdges
        }()

        return HStack(spacing: 6) {
            Button {
                popoverState.isPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.below.square.and.square.filled")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .accessibilityHidden(true)
                    Text(hasEdgeAdjustments || currentOverlay != .off ? "Edges…" : "Edges…")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: hasEdgeAdjustments || currentOverlay != .off, compact: true))
            .accessibilityLabel("Mask edges and overlay options")
            .optionTooltip(
                "Edges…",
                detail: "Adjust Feather, Expand/Contract, Clean Edges, Fine Edges and Mask Overlay display."
            )
            .popover(isPresented: $popoverState.isPresented, arrowEdge: popoverEdge) {
                edgesPopoverContent
            }

            Button {
                onDuplicateInverted?(layer.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "circle.lefthalf.filled.inverse")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .accessibilityHidden(true)
                    Text("Mask Opposite")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(onDuplicateInverted == nil)
            .accessibilityLabel("Mask Opposite")
            .optionTooltip(
                "Mask Opposite",
                detail: "Creates a paired inverted mask for the opposite region so you can grade subject and background separately."
            )
            .tutorialTarget(.duplicateInvertedMask)
        }
    }

    private var edgesPopoverContent: some View {
        let currentOverlay = smartMasks.overlay.wrappedValue
        let feather = smartMasks.refinement(layer.id, \.feather)
        let expand = smartMasks.refinement(layer.id, \.expand)
        let cleanBlack = smartMasks.refinement(layer.id, \.cleanBlack)
        let cleanWhite = smartMasks.refinement(layer.id, \.cleanWhite)
        let fineEdgesBinding = Binding(
            get: { layer.smartMask?.refinement.fineEdges ?? false },
            set: { smartMasks.setFineEdges(layer.id, $0) }
        )
        let refinement = layer.smartMask?.refinement ?? SmartMaskRefinement()
        var resetBaseline = SmartMaskRefinement()
        resetBaseline.invert = refinement.invert
        let canResetRefinement = refinement != resetBaseline || (layer.mask == .smart && !layer.strokes.isEmpty)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Mask Edges & Overlay")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                Button {
                    popoverState.isPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Edges popover")
                .optionTooltip("Close", detail: "Closes Mask Edges & Overlay options.")
            }

            LuttyPicker(
                "Mask Overlay",
                selection: smartMasks.overlay,
                choices: MaskOverlayMode.allCases.map { .init($0, $0.title) },
                isActive: currentOverlay != .off
            )
            .optionTooltip(
                "Mask Overlay",
                detail: "Shows the mask overlay colour or outline over the preview.",
                action: .toggleMaskOverlay
            )

            if layer.mask == .smart {
                LuttyDivider()

                LuttyInlineSliderRow(
                    title: "Feather",
                    value: feather,
                    range: SmartMaskRefinement.featherRange,
                    resetTo: 0,
                    readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                    labelWidth: 65,
                    readoutWidth: 44,
                    accessibilityTitle: "Mask edge feather",
                    onEditingChanged: onEditingChanged
                )
                .optionTooltip("Feather", detail: "Softens the transition at the mask edge.")

                LuttyInlineSliderRow(
                    title: "Expand",
                    value: expand,
                    range: SmartMaskRefinement.expandRange,
                    resetTo: 0,
                    readout: { $0.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0))) },
                    labelWidth: 65,
                    readoutWidth: 44,
                    accessibilityTitle: "Expand or contract mask",
                    onEditingChanged: onEditingChanged
                )
                .optionTooltip("Expand", detail: "Grows or contracts the mask boundary.")

                LuttyDisclosure(
                    "Refine Edges",
                    id: "styles.layer.maskRefine",
                    level: .group,
                    defaultExpanded: false
                ) {
                    LuttyInlineSliderRow(
                        title: "Smooth Black",
                        value: cleanBlack,
                        range: SmartMaskRefinement.cleanBlackRange,
                        resetTo: 0,
                        readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                        labelWidth: 80,
                        readoutWidth: 42,
                        accessibilityTitle: "Clean mask blacks",
                        onEditingChanged: onEditingChanged
                    )
                    .optionTooltip("Smooth Black", detail: "Pushes faint haze outside the mask down to clean black.")

                    LuttyInlineSliderRow(
                        title: "Smooth White",
                        value: cleanWhite,
                        range: SmartMaskRefinement.cleanWhiteRange,
                        resetTo: 0,
                        readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                        labelWidth: 80,
                        readoutWidth: 42,
                        accessibilityTitle: "Clean mask whites",
                        onEditingChanged: onEditingChanged
                    )
                    .optionTooltip("Smooth White", detail: "Pushes near-solid areas inside the mask up to clean white.")

                    Toggle("Fine Edges", isOn: fineEdgesBinding)
                        .optionTooltip("Fine Edges", detail: "Refines hair, fur and foliage edges against the picture.")
                        .accessibilityLabel("Refine fine mask edges")
                }
                .resetAction(
                    title: "Reset Edge Refinement",
                    detail: "Resets feather, expand, smooth black/white and fine edges. ⌘Z restores them.",
                    disabled: !canResetRefinement
                ) {
                    smartMasks.resetRefinement(layer.id)
                }
            } else {
                LuttyRowNote("Adjust Brush Hardness and Feather above to control stroke edge softness.")
            }
        }
        .padding(12)
        .frame(width: 288)
        .background(LuttyTheme.inspector)
    }

    // MARK: - Unified Video Motion Tracking (`Follow Motion`)

    private var followMotionBlock: some View {
        let isFollowing = workspace.isLocalMaskFollowingMotion(layer.id)
        let activeProgress = session.trackingProgress[layer.id]
        let isDepthTracking = (layer.smartMask?.kind == .depth) && depthSession.analysisProgress != nil
        let isTrackingNow = activeProgress != nil || isDepthTracking
        let isLost = !isTrackingNow && workspace.isLocalMaskTrackingLostAtPlayhead(layer.id)
        let statusText = workspace.localMaskTrackingStatusText(for: layer)

        let followBinding = Binding<Bool>(
            get: { isFollowing },
            set: { enabled in
                workspace.setLocalMaskFollowMotion(layer.id, enabled: enabled)
            }
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("Follow Motion", isOn: followBinding)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .disabled(!canFollowMotion && !isFollowing)
                    .accessibilityLabel("Follow Motion across video")
                    .optionTooltip(
                        "Follow Motion",
                        detail: canFollowMotion || isFollowing
                            ? "Tracks this mask automatically across video frames."
                            : (layer.mask.usesBrush
                                ? "Paint a stroke on the picture first, then enable Follow Motion."
                                : "Select an object on the picture first to follow its motion.")
                    )

                Spacer(minLength: 4)

                if let statusText {
                    Text(statusText)
                        .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(isLost ? LuttyTheme.warning : (isFollowing ? LuttyTheme.accent : LuttyTheme.secondary))
                        .lineLimit(1)
                }
            }

            if isTrackingNow {
                let frac: Double? = activeProgress?.fraction ?? depthSession.analysisProgress?.fraction
                HStack(spacing: 6) {
                    if let frac, frac.isFinite {
                        ProgressView(value: min(1, max(0, frac)))
                            .progressViewStyle(.linear)
                            .tint(LuttyTheme.accent)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                        Spacer(minLength: 4)
                    }
                    Button("Cancel") {
                        if isDepthTracking {
                            smartMasks.cancelDepthAnalysis()
                        } else {
                            smartMasks.cancelTracking(layer.id)
                        }
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel("Cancel motion tracking")
                    .optionTooltip("Cancel Tracking", detail: "Stops video motion tracking.")
                }
            } else if isLost {
                Button {
                    workspace.relockLocalMaskHere(layer.id)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "scope")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("Click object to re-lock here")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .accessibilityLabel("Click object to re-lock here")
                .optionTooltip(
                    "Re-lock Motion Tracking",
                    detail: "Re-seeds tracking on the current frame so the mask locks onto the object again."
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.mask.followMotion")
    }

    // MARK: - Summary

    private var maskSummary: String? {
        switch layer.mask {
        case .whole:
            return nil
        case .brush, .inverseBrush:
            var parts = ["Brush"]
            if layer.mask == .inverseBrush && layer.strokes.isEmpty {
                parts.append("filled")
            } else if layer.strokes.isEmpty {
                parts.append("not painted")
            } else {
                let count = layer.strokes.count
                parts.append(count == 1 ? "1 stroke" : "\(count) strokes")
            }
            if layer.mask == .inverseBrush { parts.append("Outside") }
            return parts.joined(separator: " · ")
        case .smart:
            guard let config = layer.smartMask else { return "Smart Mask" }
            if config.kind == .depth {
                let range = config.depthRange ?? DepthMaskRange()
                let near = StyleStackEditing.percent(range.near).dropLast()
                let far = StyleStackEditing.percent(range.far)
                var parts = ["Depth", "\(near)–\(far)"]
                if config.refinement.invert { parts.append("Outside") }
                return parts.joined(separator: " · ")
            }
            var parts = [config.kind == .click ? "Object" : config.kind.title]
            if let coverage = smartMasks.coverageFraction(layer.id) {
                parts.append("\(Int((coverage * 100).rounded()))%")
            }
            if config.refinement.invert { parts.append("Outside") }
            return parts.joined(separator: " · ")
        }
    }
}
