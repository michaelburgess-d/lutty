import LuttyCore
import SwiftUI

/// The looks on the whole picture, at the top of Style Library so Strength is in view as soon as a style is on.
///
/// One look is one short row: its name, with Strength under it. That height is held even with no look, so the tiles below don't move between the
/// two clicks of a double-click. Two or more looks list top first, as they apply.
struct LookBaseStackView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let baseLooks = workspace.baseLookLayers
        let linkedOthers = workspace.selection.map { workspace.linkedLookOtherCount(for: $0) } ?? 0
        VStack(alignment: .leading, spacing: 6) {
            if baseLooks.isEmpty {
                Text(workspace.selection == nil ? "Open a photo or video to add a style" : "No style on this picture")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: LookBaseStackRow.singleRowHeight, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if baseLooks.count >= 2 {
                        LuttyGroupLabel("Active Looks", detail: "\(baseLooks.count) stacked")
                    }
                    // Displayed top-first (topmost look applies last), matching Lutty's layer stack convention.
                    let topFirst = Array(baseLooks.reversed())
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(topFirst.enumerated()), id: \.element.id) { index, layer in
                            LookBaseStackRow(
                                workspace: workspace,
                                layer: layer,
                                canMoveUp: index > 0,
                                canMoveDown: index < topFirst.count - 1,
                                isOnly: baseLooks.count == 1
                            )
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(baseLooks.count == 1 ? "Active look" : "Active looks stack, top first")
                    .accessibilityIdentifier("lutty.styles.baseLookStack")
                }
                .tutorialTarget(.lookStrength)
            }
            if linkedOthers > 0, let current = workspace.selection {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(linkedOthers == 1 ? "Linked with 1 other" : "Linked with \(linkedOthers) others")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Unlink") {
                        workspace.unlinkLooks([current])
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .accessibilityLabel("Unlink look")
                    .accessibilityIdentifier("lutty.styles.linkedLook.unlink")
                    .optionTooltip(
                        "Unlink Look",
                        detail: "Takes this file out of the linked group. Its current look stays as it is."
                    )
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.styles.linkedLook")
            }
        }
    }
}

private struct LookBaseStackRow: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision
    let canMoveUp: Bool
    let canMoveDown: Bool
    /// The only look on the picture, which needs no order and fits its name and Strength in one short row.
    let isOnly: Bool

    static let singleRowHeight: CGFloat = 46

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

    private var eyeButton: some View {
        Button {
            _ = workspace.updateStyleLayer(
                layer.id,
                (layer.enabled ? "Hide " : "Show ") + layer.name
            ) { $0.enabled.toggle() }
        } label: {
            Image(systemName: layer.enabled ? "eye" : "eye.slash")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus()
        .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
        .optionTooltip(
            layer.enabled ? "Hide Look" : "Show Look",
            detail: "Turns \(layer.name) \(layer.enabled ? "off" : "on") and keeps its strength and place.",
            action: workspace.selectedStyleLayer == layer.id ? .toggleStyle : nil
        )
    }

    @ViewBuilder
    private var slidersChip: some View {
        if hasAdjustments {
            LuttyChip(
                "Sliders",
                icon: "slider.horizontal.3",
                detail: "\(layer.name) also carries adjustments. Shows them here, so you can edit them or move them to Adjustments.",
                isSelected: rowState.editingAdjustments
            ) {
                rowState.editingAdjustments.toggle()
            }
            .fixedSize()
            .accessibilityLabel(rowState.editingAdjustments ? "Hide adjustments on \(layer.name)" : "Edit adjustments on \(layer.name)")
        }
    }

    private var removeButton: some View {
        LuttyCloseButton(label: "Remove \(layer.name)", detail: "Takes \(layer.name) off the picture. ⌘Z restores it.") {
            workspace.removeStyleLayer(layer.id)
        }
    }

    private func moveButton(up: Bool) -> some View {
        let enabled = up ? canMoveUp : canMoveDown
        return Button {
            workspace.moveBaseLookLayer(layer.id, by: up ? 1 : -1)
        } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .disabled(!enabled)
        .opacity(enabled ? 1 : LuttyTheme.disabledOpacity)
        .accessibilityLabel("Move \(layer.name) \(up ? "up" : "down")")
        .optionTooltip(up ? "Move Look Up" : "Move Look Down",
                       detail: up ? "Applies \(layer.name) later, over the look above it."
                           : "Applies \(layer.name) earlier, under the look below it.")
    }

    private func strengthRow(title: String, labelWidth: CGFloat) -> some View {
        LuttyInlineSliderRow(
            title: title,
            value: strengthBinding,
            range: 0...1,
            resetTo: StyleLayerDecision().strength,
            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
            labelWidth: labelWidth,
            readoutWidth: 42,
            accessibilityTitle: "\(layer.name) Strength",
            onEditingChanged: workspace.sliderEditing
        )
        .disabled(!layer.enabled)
        .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
        .optionTooltip("Strength", detail: "Sets how strongly \(layer.name) shows on the picture.")
    }

    private var nameLabel: some View {
        Text(layer.name)
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
            .italic(!layer.enabled)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isOnly && !hasAdjustments {
                HStack(spacing: 4) {
                    eyeButton
                    // Above the slider, where there is room for a whole style name.
                    VStack(alignment: .leading, spacing: 0) {
                        nameLabel
                            .optionTooltip(layer.name, detail: "The style on this picture. Drag to set its strength.")
                            .accessibilityHidden(true)
                        strengthRow(title: "", labelWidth: 0)
                    }
                    removeButton
                }
                .frame(minHeight: Self.singleRowHeight)
            } else {
                HStack(spacing: 4) {
                    eyeButton
                    nameLabel.frame(maxWidth: .infinity, alignment: .leading)
                    slidersChip
                    if !isOnly {
                        moveButton(up: true)
                        moveButton(up: false)
                    }
                    removeButton
                }
                strengthRow(title: "Strength", labelWidth: 56)
            }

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
                            detail: "Moves these sliders into Adjustments. ⌘Z restores this look."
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
        .padding(.horizontal, isOnly ? 0 : 8)
        .padding(.vertical, isOnly ? 0 : 6)
        .background {
            if !isOnly { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.baseLookStack.row.\(layer.id.uuidString)")
    }
}
