import LuttyCore
import SwiftUI

/// Pinned Level 2 breadcrumb header directly below the `Styles › Look` masthead (`Plan 107`).
/// Shown ONLY when drilled into a Local Mask (`workspace.showsStylesTargetHeader == true`),
/// keeping Level 1 (`Whole Picture`) free of target-banner clutter.
struct StylesEditingTargetHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var conflict = StylesBrushConflictNotice.shared

    var body: some View {
        if let layer = workspace.drilledLocalMaskLayer {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Button {
                        workspace.exitLocalMaskDrillIn()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("Whole Picture")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Back to Whole Picture")
                    .accessibilityIdentifier("lutty.styles.target.wholeImage")
                    .optionTooltip(
                        "Whole Picture",
                        detail: "Returns to the Whole Picture inspector and exits mask editing."
                    )

                    Spacer(minLength: 4)

                    Button("Done") {
                        workspace.exitLocalMaskDrillIn()
                    }
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Done editing \(layer.name)")
                    .accessibilityIdentifier("lutty.styles.target.done")
                    .optionTooltip(
                        "Done Editing Mask",
                        detail: "Finishes editing \(layer.name) and returns to Whole Picture."
                    )
                }

                HStack(spacing: 6) {
                    Image(systemName: Self.maskKindSymbol(for: layer))
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)

                    Text("Mask:")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: true, vertical: false)

                    TextField("Mask name", text: nameBinding(for: layer))
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background {
                            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius)
                        }
                        .accessibilityLabel("Mask name")
                        .optionTooltip("Mask Name", detail: "Rename this local mask.")

                    Button {
                        _ = workspace.updateStyleLayer(
                            layer.id,
                            (layer.enabled ? "Hide " : "Show ") + layer.name
                        ) { $0.enabled.toggle() }
                    } label: {
                        Image(systemName: layer.enabled ? "eye" : "eye.slash")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                            .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
                    .optionTooltip(
                        layer.enabled ? "Hide Mask" : "Show Mask",
                        detail: "Toggles \(layer.name) on or off without losing its mask, style or adjustments."
                    )
                }

                LuttyInlineSliderRow(
                    title: "Strength",
                    value: strengthBinding(for: layer),
                    range: 0...1,
                    resetTo: StyleLayerDecision().strength,
                    readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                    labelWidth: 56,
                    readoutWidth: 42,
                    accessibilityTitle: "\(layer.name) Strength",
                    onEditingChanged: workspace.sliderEditing
                )
                .disabled(!layer.enabled)
                .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
                .optionTooltip(
                    "Mask Strength",
                    detail: "Scales the overall strength of this mask's style and adjustments together."
                )

                if let guardNotice = workspace.brushTileGuardNotice {
                    Label(guardNotice, systemImage: "exclamationmark.circle")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                        .accessibilityLabel(guardNotice)
                }

                if let conflictMessage = conflict.message, workspace.isStyleBrushTargetActive,
                   conflictMessage != workspace.brushTileGuardNotice {
                    Label(conflictMessage, systemImage: "exclamationmark.circle")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                }
            }
            .padding(8)
            .background {
                LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Editing mask \(layer.name)")
            .accessibilityIdentifier("lutty.styles.targetHeader")
        }
    }

    private func nameBinding(for layer: StyleLayerDecision) -> Binding<String> {
        Binding(
            get: {
                workspace.drilledLocalMaskLayer?.name ?? layer.name
            },
            set: { newValue in
                guard let index = workspace.grade.styleLayers.firstIndex(where: { $0.id == layer.id }) else { return }
                guard workspace.grade.styleLayers[index].name != newValue else { return }
                var layers = workspace.grade.styleLayers
                layers[index].name = newValue
                workspace.grade.styleLayers = layers
            }
        )
    }

    private func strengthBinding(for layer: StyleLayerDecision) -> Binding<Double> {
        Binding(
            get: {
                workspace.drilledLocalMaskLayer?.strength ?? layer.strength
            },
            set: { newValue in
                let clamped = PictureAdjustments.clamp(newValue, to: 0...1)
                guard let index = workspace.grade.styleLayers.firstIndex(where: { $0.id == layer.id }) else { return }
                guard abs(workspace.grade.styleLayers[index].strength - clamped) > 1e-9 else { return }
                var layers = workspace.grade.styleLayers
                layers[index].strength = clamped
                workspace.grade.styleLayers = layers
            }
        )
    }

    static func maskKindSymbol(for layer: StyleLayerDecision) -> String {
        switch layer.mask {
        case .whole:
            return "square"
        case .brush, .inverseBrush:
            return "paintbrush.pointed"
        case .smart:
            switch layer.smartMask?.kind {
            case .subject: return "person.crop.rectangle"
            case .person: return "person.2"
            case .click, .object: return "viewfinder"
            case .depth: return "square.3.layers.3d"
            case .cameraSky: return "cloud.sun"
            case .cameraHair, .cameraSkin: return "face.smiling"
            default: return "circle.dashed"
            }
        }
    }

    static func maskKindLabel(for layer: StyleLayerDecision) -> String {
        switch layer.mask {
        case .whole:
            return "Whole"
        case .brush, .inverseBrush:
            return "Brush"
        case .smart:
            guard let kind = layer.smartMask?.kind else { return "Smart" }
            return kind == .click ? "Object" : kind.title
        }
    }
}
