import LuttyCore
import SwiftUI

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

    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if brush.enabled {
                paintingControls
            } else if mode == .brushMask {
                idleBrushControls
            } else if !layer.strokes.isEmpty {
                HStack(spacing: 5) {
                    undoStrokeButton
                    clearButton
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Idle (.brushMask)

    private var idleBrushControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                brush.erases = false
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
            .disabled(!layer.enabled || !layer.hasActiveContent)
            .accessibilityLabel("Paint on Picture")
            .optionTooltip("Paint on Picture", detail: "Paint this layer onto the picture.", action: .toggleBrush)

            HStack(spacing: 5) {
                fillButton
                clearButton
                Spacer(minLength: 4)
                moreMenu
            }
        }
    }

    // MARK: - Painting (brush.enabled)

    private var paintingControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            LuttySegments(
                title: "Brush mode",
                selection: $brush.erases,
                choices: [.init(false, "Paint"), .init(true, "Erase")],
                showsTitle: true
            )

            LuttyInlineSliderRow(
                title: "Size",
                value: $brush.radius,
                range: StyleBrushDefaults.sizeRange,
                resetTo: settings.brushDefaults.size,
                readout: { $0.formatted(.percent.precision(.fractionLength(0...1))) },
                isAtDefault: { abs($0 - settings.brushDefaults.size) < 1e-9 },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Brush Size",
                undoable: false
            )
            .optionTooltip("Size", detail: "Brush radius relative to the picture's shorter side. Press [ or ] to resize.")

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
            .optionTooltip("Hardness", detail: "How much of the brush stays solid before its edge softens.")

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
            .optionTooltip("Feather", detail: "Extend new strokes past the brush size with a soft edge.")

            HStack(spacing: 5) {
                undoStrokeButton
                if mode == .brushMask {
                    fillButton
                }
                clearButton
                Spacer(minLength: 2)
                moreMenu
            }

            LuttyRowNote(polarityNote)
        }
    }

    // MARK: - Action Buttons & Secondary Menu

    private var undoStrokeButton: some View {
        Button {
            update(layer.id) { _ = $0.strokes.popLast() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .medium))
                    .accessibilityHidden(true)
                Text("Undo Stroke")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(CompactBrushActionButtonStyle())
        .disabled(layer.strokes.isEmpty)
        .accessibilityLabel("Undo Stroke")
        .optionTooltip("Undo Stroke", detail: "Remove the last brush stroke.", action: .undoStroke)
    }

    private var fillButton: some View {
        Button {
            if let onFillMask {
                onFillMask(layer.id)
            } else {
                update(layer.id) {
                    $0.mask = .inverseBrush
                    $0.strokes.removeAll()
                }
                brush.erases = false
                if layer.enabled && layer.hasActiveContent { brush.enabled = true }
            }
        } label: {
            Text("Fill")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(CompactBrushActionButtonStyle())
        .disabled(!layer.enabled || !layer.hasActiveContent)
        .accessibilityLabel("Fill Mask")
        .optionTooltip("Fill Mask", detail: "Fill the entire frame with this layer so you can brush it out.")
    }

    private var clearButton: some View {
        let isDisabled = mode == .smartRefinement
            ? layer.strokes.isEmpty
            : (layer.strokes.isEmpty && layer.mask != .inverseBrush)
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
        }
        .buttonStyle(CompactBrushActionButtonStyle())
        .disabled(isDisabled)
        .accessibilityLabel(mode == .smartRefinement ? "Clear Brush Strokes" : "Clear Mask")
        .optionTooltip(
            mode == .smartRefinement ? "Clear Brush Strokes" : "Clear Mask",
            detail: mode == .smartRefinement
                ? "Remove all brush refinement strokes from this smart mask."
                : "Clear all brush strokes and reset the mask to empty."
        )
    }

    private var moreMenu: some View {
        let defaults = settings.brushDefaults
        let matchesDefaults = abs(brush.radius - defaults.size) < 1e-9
            && abs(brush.hardness - defaults.hardness) < 1e-9
            && abs(brush.feather - defaults.feather) < 1e-9

        return Menu {
            Button("Reset Brush to Defaults") {
                brush.apply(settings.brushDefaults)
            }
            .disabled(matchesDefaults)

            Button("Duplicate Layer with Inverted Mask") {
                onDuplicateInverted?(layer.id)
            }
            .disabled(layer.mask == .whole || onDuplicateInverted == nil)

            Divider()

            Button("Default Brush Settings…") {
                onOpenBrushSettings?()
            }
            .disabled(onOpenBrushSettings == nil)
        } label: {
            HStack(spacing: 3) {
                Text("More")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 6)
            .frame(minHeight: LuttyTheme.actionMinSize)
            .background { LuttyTheme.optionSurface(selected: false) }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More brush and mask actions")
        .optionTooltip("More Actions", detail: "Reset brush defaults, duplicate with an inverted mask, or open Default Brush Settings.")
    }

    // MARK: - Helpers

    private var polarityNote: String {
        // Smart-mask brush strokes composite after `refinement.invert`, so only `.inverseBrush`
        // inverts painting/erasing polarity (StyleLayers.swift:174-247, StyleBrushCanvas.swift:135).
        let hidesLayer = brush.erases != (layer.mask == .inverseBrush)
        switch (brush.erases, hidesLayer) {
        case (false, false): return "Painting reveals this layer."
        case (false, true): return "Painting hides this layer."
        case (true, true): return "Erasing hides this layer."
        case (true, false): return "Erasing reveals this layer."
        }
    }

    private func update(_ id: UUID, transform: (inout StyleLayerDecision) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        transform(&layers[index])
    }
}

/// Compact flat action button matching `LuttyButtonStyle` with tighter horizontal padding so `Undo Stroke`,
/// `Fill`, `Clear`, and `More ▾` fit cleanly on one row at 304 pt content width.
private struct CompactBrushActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 6)
            .frame(minWidth: LuttyTheme.actionMinSize, minHeight: LuttyTheme.actionMinSize)
            .background {
                ZStack {
                    if configuration.isPressed {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.1))
                    }
                    LuttyTheme.optionSurface(selected: false)
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.42)
    }
}

/// Top-level Mask section for the selected style layer (`id: "styles.mask"`), locking open while painting.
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

    var body: some View {
        LuttyDisclosure("Mask", id: "styles.mask", systemImage: "circle.dashed",
                        detail: maskSummary, revealed: brush.enabled, locked: brush.enabled) {
            StyleLayerMaskRow(
                layer: layer,
                context: smartMasks,
                onEditingChanged: onEditingChanged,
                brushRefinementContent: {
                    AnyView(
                        StyleBrushToolBlock(
                            layer: layer,
                            layers: $layers,
                            brush: $brush,
                            mode: .smartRefinement,
                            onFillMask: onFillMask,
                            onClearMask: onClearMask,
                            onDuplicateInverted: onDuplicateInverted,
                            onOpenBrushSettings: onOpenBrushSettings
                        )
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
                    onOpenBrushSettings: onOpenBrushSettings
                )
            }
        }
        .resetAction(title: "Reset Layer Mask",
                     detail: "Clear this layer's mask and apply it to the whole frame.",
                     disabled: !canResetMask || onResetMask == nil) {
            onResetMask?()
        }
    }

    private var maskSummary: String {
        switch layer.mask {
        case .whole:
            return "Whole Frame"
        case .brush, .inverseBrush:
            if brush.enabled {
                return "Brush · painting"
            }
            if layer.mask == .inverseBrush && layer.strokes.isEmpty {
                return "Brush · filled"
            }
            if layer.strokes.isEmpty {
                return "Brush · not painted"
            }
            let strokeText = layer.strokes.count == 1 ? "1 stroke" : "\(layer.strokes.count) strokes"
            return layer.mask == .inverseBrush
                ? "Brush · inverted · \(strokeText)"
                : "Brush · \(strokeText)"
        case .smart:
            guard let config = layer.smartMask else { return "Smart Mask" }
            if config.kind == .depth {
                let range = config.depthRange ?? DepthMaskRange()
                let near = StyleStackEditing.percent(range.near).dropLast()
                let far = StyleStackEditing.percent(range.far)
                return "Depth · \(near)–\(far)"
                    + (config.refinement.invert ? " · inverted" : "")
                    + (brush.enabled ? " · refining" : "")
            }
            return config.kind.title
                + (config.refinement.invert ? " · inverted" : "")
                + (brush.enabled ? " · refining" : "")
        }
    }
}
