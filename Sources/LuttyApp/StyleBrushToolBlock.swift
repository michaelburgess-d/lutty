import CoreGraphics
import LuttyCore
import SwiftUI

/// `32×18` white-on-black matte thumbnail for a masked layer row and the `Mask` section header (`UX-057`).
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
                .optionTooltip("Mask Thumbnail", detail: "Selects \(layer.name) and shows its mask overlay on the preview.")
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

/// Shared brush tool block used by both Brush masks and Smart Mask `Refine with Brush` (Plan 34).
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

            if brush.enabled {
                paintingControls
            } else if mode == .brushMask {
                idleBrushControls
            } else if !layer.strokes.isEmpty {
                LuttyFlowLayout(spacing: 5, rowSpacing: 6) {
                    undoStrokeButton
                    clearButton
                }
            }

            if mode == .brushMask, workspace.isVideo, layer.mask.usesBrush, !layer.strokes.isEmpty {
                trackBrushRow
            }

            if mode == .smartRefinement, brush.enabled, workspace.isVideo {
                LuttyRowNote("Refinement strokes stay fixed in the frame.")
            }
        }
        .onChange(of: brush.stickyObject) { _, isSticky in
            onStickyModeChanged?(isSticky)
        }
    }

    // MARK: - Brush Mode Header (Paint | Sticky Object)

    private var stickyModeBinding: Binding<Bool> {
        Binding(
            get: { brush.stickyObject },
            set: { isSticky in
                brush.stickyObject = isSticky
                if isSticky, !brush.enabled, !paintAvailability.isDisabled {
                    brush.erases = false
                    brush.enabled = true
                }
            }
        )
    }

    private var brushModeSegment: some View {
        LuttySegments(
            title: "Brush mode",
            selection: stickyModeBinding,
            choices: [.init(false, "Paint"), .init(true, "Sticky Object")],
            showsTitle: true,
            detail: { isSticky in
                isSticky
                    ? "Sticky Object treats your stroke as 'this object' and snaps the mask to its edges."
                    : "Paint or erase mask strokes directly on the picture."
            }
        )
        .optionTooltip(
            "Brush Mode",
            detail: "Sticky Object treats your stroke as 'this object' and snaps the mask to its edges."
        )
        .tutorialTarget(.maskSticky)
    }

    // MARK: - Idle (.brushMask)

    private var paintAvailability: ActionAvailability {
        ActionAvailability.when(
            layer.enabled && layer.hasActiveContent,
            item: "Paint on Picture",
            requirement: !layer.enabled ? "show this layer first" : "choose a style or move an adjustment slider first"
        )
    }

    private var idleBrushControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            brushModeSegment
                .disabled(paintAvailability.isDisabled)

            Button {
                // Universal polarity: a filled (`.inverseBrush`) layer resumes in Erase so the first
                // stroke brushes out; every other brush layer resumes in Paint, which reveals.
                brush.erases = (layer.mask == .inverseBrush)
                brush.enabled = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "paintbrush.pointed")
                        .accessibilityHidden(true)
                    Text("Paint on Picture")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let key = settings.shortcuts.bindings(for: .toggleBrush).first?.display {
                        Text(key)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.accent.opacity(0.75))
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(paintAvailability.isDisabled)
            .accessibilityLabel("Paint on Picture")
            .optionTooltip(
                "Paint on Picture",
                detail: paintAvailability.tooltip(whenEnabled: layer.mask == .inverseBrush
                    ? "Brushes this filled layer out of the picture, starting in Erase. Paint reveals it again. Strokes undo one at a time."
                    : "Reveals this layer on the picture with a soft brush. Erase hides it again. Strokes undo one at a time."),
                action: .toggleBrush
            )

            LuttyFlowLayout(spacing: 5, rowSpacing: 6) {
                fillButton
                clearButton
                moreMenu
            }
        }
    }

    // MARK: - Painting (brush.enabled)

    private var paintingControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            brushModeSegment

            LuttySegments(
                title: "Brush action",
                selection: $brush.erases,
                choices: [.init(false, "Paint"), .init(true, "Erase")],
                showsTitle: true,
                detail: { erases in
                    if brush.stickyObject {
                        return erases
                            ? "Marks neighbouring objects or background to exclude from the sticky object."
                            : "Scribble over an object to snap the mask to its edges."
                    }
                    return erases
                        ? "Hides this layer where you brush."
                        : "Reveals this layer where you brush."
                }
            )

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

            LuttyRowNote(brush.stickyObject ? stickyModeNote : paintingExitNote)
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
            detail: availability.tooltip(whenEnabled: "Removes the last brush stroke on this layer."),
            action: .undoStroke
        )
    }

    private var fillButton: some View {
        let availability = ActionAvailability.when(
            layer.enabled && layer.hasActiveContent,
            item: "Fill Mask",
            requirement: !layer.enabled ? "show this layer first" : "choose a style or move a slider first"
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
            // Filling selects Erase so the next stroke brushes out from the filled layer.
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
            detail: availability.tooltip(whenEnabled: "Fills the whole frame with this layer and selects Erase so you can brush it out. ⌘Z restores it.")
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
                    ? "Removes all brush refinement strokes from this smart mask. ⌘Z restores them."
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
        let duplicateAvailability = ActionAvailability.when(
            layer.mask != .whole && onDuplicateInverted != nil,
            item: "Duplicate Layer with Inverted Mask",
            requirement: "mask this layer first"
        )

        return LuttyTitleMenu(
            "More",
            detail: "Resets brush defaults, duplicates with an inverted mask, or opens Default Brush Settings.",
            accessibilityLabel: "More brush and mask actions"
        ) {
            Button(resetBrushAvailability.inlineLabel("Reset Brush to Defaults")) {
                brush.apply(settings.brushDefaults)
            }
            .disabled(resetBrushAvailability.isDisabled)
            .help(resetBrushAvailability.menuHelpTag ?? "Return Size, Hardness and Feather to your Settings defaults.")

            Button(duplicateAvailability.inlineLabel("Duplicate Layer with Inverted Mask")) {
                onDuplicateInverted?(layer.id)
            }
            .disabled(duplicateAvailability.isDisabled)
            .help(duplicateAvailability.menuHelpTag ?? "Create a copy of this layer affecting the opposite area.")

            Divider()

            Button("Default Brush Settings…") {
                onOpenBrushSettings?()
            }
            .disabled(onOpenBrushSettings == nil)
        }
        .fixedSize()
    }

    // MARK: - Video Brush Tracking

    /// Compact video-only tracking row for manual brush masks, reusing the Smart Mask tracking
    /// grammar: strokes are `Fixed in Frame` until `Track Brush` makes them follow motion.
    private var trackBrushRow: some View {
        HStack(spacing: 6) {
            if layer.brushTrack == nil {
                Label("Fixed in Frame", systemImage: "pin")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    workspace.trackBrushLayer(layer.id, scope: .segment)
                } label: {
                    Text("Track Brush")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .accessibilityLabel("Track brush strokes across video")
                .optionTooltip("Track Brush", detail: "Follows the painted area as it moves, until the next cut.")
            } else {
                Label("Following Motion", systemImage: "scope")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    workspace.clearBrushTrack(for: layer.id)
                } label: {
                    Text("Clear Track")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel("Clear brush track")
                .optionTooltip("Clear Track", detail: "Returns these strokes to fixed positions in the frame. ⌘Z restores the track.")
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Helpers

    /// Live brush-size keys: style-brush resizing shares the Retouch size chords (`[` / `]` by default).
    private var smallerBrushKey: String {
        settings.shortcuts.bindings(for: .smallerRetouchBrush).first?.display ?? "["
    }

    private var largerBrushKey: String {
        settings.shortcuts.bindings(for: .largerRetouchBrush).first?.display ?? "]"
    }

    private var stickyModeNote: String {
        if brush.erases {
            return "Erase marks areas to exclude from the object. Esc cancels."
        }
        return "Scribble over an object to snap the mask to its edges. Esc cancels."
    }

    /// Painting footer naming the live Toggle Brush chord instead of a hardcoded key.
    private var paintingExitNote: String {
        if let key = settings.shortcuts.bindings(for: .toggleBrush).first?.display {
            return "\(polarityNote) Done, \(key) or Esc stops painting."
        }
        return "\(polarityNote) Done or Esc stops painting."
    }

    private var polarityNote: String {
        // Universal polarity on every mask type: Paint (`erases == false`) always reveals the layer
        // and Erase (`erases == true`) always hides it; `.inverseBrush` inversion is resolved inside
        // the canvas/core stroke mapping, never by negating these verbs in the inspector.
        brush.erases ? "Erasing hides this layer." : "Painting reveals this layer."
    }

    private func update(_ id: UUID, transform: (inout StyleLayerDecision) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        transform(&layers[index])
    }
}

/// Top-level Mask section for the selected style layer (`id: "styles.mask"`), always freely collapsible (`IDEAS.md:7`).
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

    private var sectionDetail: String {
        if let maskSummary {
            return "\(layer.name) · \(maskSummary)"
        }
        return layer.name
    }

    var body: some View {
        // Never lock or force this disclosure from brush state (`IDEAS.md:7`): it stays freely
        // collapsible while painting so Adjustments can stay co-visible.
        LuttyDisclosure("Mask", id: "styles.mask", systemImage: "circle.dashed",
                        detail: sectionDetail) {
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
        .resetAction(title: "Reset Layer Mask",
                     detail: "Clears this layer's mask so it affects the whole frame. ⌘Z restores it.",
                     target: "Whole Frame",
                     disabled: !canResetMask || onResetMask == nil) {
            onResetMask?()
        }
        .onChange(of: brush.enabled) { _, enabled in
            if enabled {
                LuttySettings.shared.setSections(["styles.mask.controls"], expanded: false)
            }
        }
    }

    /// Collapsed header summary (`UX-048`, `UX-057`, `UX-212`): blank (`nil`) at default `.whole`,
    /// keeps live stroke counts even while painting, reports smart-mask frame coverage, and labels >4-person crowds.
    private var maskSummary: String? {
        switch layer.mask {
        case .whole:
            return nil
        case .brush, .inverseBrush:
            var parts = ["Brush"]
            if layer.mask == .inverseBrush && layer.strokes.isEmpty {
                parts.append("filled")
            } else if layer.strokes.isEmpty {
                parts.append("not painted yet")
            } else {
                if layer.mask == .inverseBrush { parts.append("inverted") }
                let count = layer.strokes.count
                parts.append(count == 1 ? "1 stroke" : "\(count) strokes")
            }
            if brush.enabled { parts.append(brush.stickyObject ? "sticky object" : "painting") }
            return parts.joined(separator: " · ")
        case .smart:
            guard let config = layer.smartMask else { return "Smart Mask" }
            if smartMasks.isCrowdFallback(layer.id) {
                var parts = ["Person", "all (crowd)"]
                if config.refinement.invert { parts.append("inverted") }
                if brush.enabled { parts.append(brush.stickyObject ? "sticky object" : "refining") }
                return parts.joined(separator: " · ")
            }
            if config.kind == .depth {
                let range = config.depthRange ?? DepthMaskRange()
                let near = StyleStackEditing.percent(range.near).dropLast()
                let far = StyleStackEditing.percent(range.far)
                var parts = ["Depth", "\(near)–\(far)"]
                if config.refinement.invert { parts.append("inverted") }
                if brush.enabled { parts.append(brush.stickyObject ? "sticky object" : "refining") }
                return parts.joined(separator: " · ")
            }
            var parts = [config.kind.title]
            if let coverage = smartMasks.coverageFraction(layer.id) {
                parts.append("\(Int((coverage * 100).rounded()))% of frame")
            }
            if config.refinement.invert { parts.append("inverted") }
            if brush.enabled { parts.append(brush.stickyObject ? "sticky object" : "refining") }
            return parts.joined(separator: " · ")
        }
    }
}
