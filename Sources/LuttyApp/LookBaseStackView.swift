import LuttyCore
import SwiftUI

/// Compact multi-LUT base stack rendered directly beneath the Styles Palette at Level 1 (`Whole Picture`)
/// whenever one or more whole-frame looks (`mask == .whole`) are active (`Plan 107`).
struct LookBaseStackView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let baseLooks = workspace.baseLookLayers
        if !baseLooks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                LuttyDivider()

                HStack(spacing: 6) {
                    Text("Active Looks")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    if baseLooks.count >= 2 {
                        Text("\(baseLooks.count) stacked")
                            .font(LuttyTheme.microFont.weight(.medium).monospacedDigit())
                            .foregroundStyle(LuttyTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                    }
                }

                // Displayed top-first (topmost look applies last), matching Lutty's layer stack convention.
                let topFirst = Array(baseLooks.reversed())
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(topFirst.enumerated()), id: \.element.id) { index, layer in
                        LookBaseStackRow(
                            workspace: workspace,
                            layer: layer,
                            canMoveUp: baseLooks.count >= 2 && index > 0,
                            canMoveDown: baseLooks.count >= 2 && index < topFirst.count - 1,
                            showsReorder: baseLooks.count >= 2
                        )
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Active looks stack, top first")
                .accessibilityIdentifier("lutty.styles.baseLookStack")
            }
            .padding(.top, 2)
            .tutorialTarget(.lookStrength)
        }
    }
}

private struct LookBaseStackRow: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision
    let canMoveUp: Bool
    let canMoveDown: Bool
    let showsReorder: Bool
    @StateObject private var rowState = RowState()

    @MainActor
    private final class RowState: ObservableObject {
        @Published var editingAdjustments = false
    }

    private var hasAdjustments: Bool {
        layer.hasEffectiveAdjustments || (layer.isAdjustmentLayer && layer.styleKey == nil)
    }

    private var strengthBinding: Binding<Double> {
        Binding(
            get: {
                workspace.baseLookLayers.first(where: { $0.id == layer.id })?.strength ?? layer.strength
            },
            set: { newValue in
                let clamped = PictureAdjustments.clamp(newValue, to: 0...1)
                var layers = workspace.displayedStyleLayers.wrappedValue
                guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
                guard abs(layers[index].strength - clamped) > 1e-9 else { return }
                layers[index].strength = clamped
                workspace.displayedStyleLayers.wrappedValue = layers
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Button {
                    _ = workspace.updateStyleLayer(
                        layer.id,
                        (layer.enabled ? "Hide " : "Show ") + layer.name
                    ) { $0.enabled.toggle() }
                } label: {
                    Image(systemName: layer.enabled ? "eye" : "eye.slash")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                        .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
                .optionTooltip(
                    layer.enabled ? "Hide Look" : "Show Look",
                    detail: "Toggles \(layer.name) without losing its strength or stack order."
                )

                Text(layer.name)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .italic(!layer.enabled)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if hasAdjustments {
                    Button {
                        rowState.editingAdjustments.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("Adj")
                                .font(LuttyTheme.microFont.weight(.semibold))
                        }
                        .foregroundStyle(rowState.editingAdjustments ? LuttyTheme.accent : LuttyTheme.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            rowState.editingAdjustments ? LuttyTheme.accent.opacity(0.16) : LuttyTheme.raised,
                            in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(rowState.editingAdjustments ? "Hide adjustments on \(layer.name)" : "Edit adjustments on \(layer.name)")
                    .optionTooltip(
                        "Layer Adjustments",
                        detail: "Inspect and edit the adjustments carried by \(layer.name), or move them to Whole Picture Adjustments."
                    )
                }

                if showsReorder {
                    HStack(spacing: 2) {
                        Button {
                            workspace.moveBaseLookLayer(layer.id, by: 1)
                        } label: {
                            Text("↑")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .foregroundStyle(canMoveUp ? LuttyTheme.primary : LuttyTheme.secondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canMoveUp)
                        .opacity(canMoveUp ? 1 : LuttyTheme.disabledOpacity)
                        .accessibilityLabel("Move \(layer.name) up")
                        .optionTooltip("Move Look Up", detail: "Moves \(layer.name) higher in the Active Looks stack so it applies later.")

                        Button {
                            workspace.moveBaseLookLayer(layer.id, by: -1)
                        } label: {
                            Text("↓")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .foregroundStyle(canMoveDown ? LuttyTheme.primary : LuttyTheme.secondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canMoveDown)
                        .opacity(canMoveDown ? 1 : LuttyTheme.disabledOpacity)
                        .accessibilityLabel("Move \(layer.name) down")
                        .optionTooltip("Move Look Down", detail: "Moves \(layer.name) lower in the Active Looks stack so it applies earlier.")
                    }
                }

                Button {
                    workspace.removeStyleLayer(layer.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(layer.name)")
                .optionTooltip("Remove Look", detail: "Removes \(layer.name) from the Active Looks stack. ⌘Z restores it.")
            }

            LuttyInlineSliderRow(
                title: "Strength",
                value: strengthBinding,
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
            .optionTooltip("Strength", detail: "Adjusts how strongly \(layer.name) blends onto the picture.")

            if hasAdjustments && rowState.editingAdjustments {
                VStack(alignment: .leading, spacing: 6) {
                    LuttyDivider()
                    HStack(spacing: 6) {
                        Text("Carried Adjustments")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer(minLength: 4)
                        Button("Move to Adjustments") {
                            rowState.editingAdjustments = false
                            workspace.bakeBaseLayerAdjustmentsToWholePicture(layer.id)
                        }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .optionTooltip(
                            "Move to Whole Picture Adjustments",
                            detail: "Moves these sliders into Whole Picture Adjustments so you can edit them directly. ⌘Z restores this layer."
                        )
                    }
                    PictureAdjustmentControls(
                        adjustments: workspace.baseLayerAdjustmentBinding(for: layer.id),
                        onEditingChanged: workspace.sliderEditing,
                        onAuto: nil,
                        autoNotes: [:],
                        paletteAnchors: false,
                        mode: .adjustmentLayer,
                        headerTitle: layer.name,
                        resetTitle: "Reset \(layer.name)",
                        showsHeader: false,
                        showsHeaderReset: false,
                        onResetAll: { workspace.resetAdjustmentLayer(layer.id) },
                        onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: layer.id) },
                        onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .adjustmentLayer, layerID: layer.id) },
                        rendersScene: workspace.grade.rendersScene,
                        isVideo: workspace.isVideo
                    )
                    .disabled(!layer.enabled || workspace.selection == nil)
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.baseLookStack.row.\(layer.id.uuidString)")
    }
}
