import LuttyCore
import SwiftUI

/// Adjustments for one style layer, shared by the layer's row in Style Layers and by its library tile's context
/// menu, so both reach the same actions for the same target. The heading names the layer and its state, so a menu
/// that lists two layers with the same style says which one each action changes.
struct StyleLayerMenu: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision
    /// False inside a submenu whose title already names the layer.
    var showsHeading = true
    /// Optional sheet trigger for saving an adjustment layer as a reusable Custom Style.
    var onSaveCustomStyle: ((StyleLayerDecision) -> Void)? = nil

    private static let strengths = [0.25, 0.5, 0.75, 1.0]
    private static let textureTitles = ["None", "Low", "Medium", "High"]
    private static let textureValues = [0.0, 0.25, 0.5, 0.8]

    /// Shared with `StyleLayerControls`, which shows the selected layer's settings below the layer rows.
    nonisolated static let settingsExpandedKey = "LuttyStyleLayerSettingsExpanded"

    var body: some View {
        if showsHeading {
            Section(StyleStackEditing.heading(layer)) { items }
        } else {
            items
        }
    }

    @ViewBuilder private var items: some View {
        Button("Show Layer Settings") {
            UserDefaults.standard.set(true, forKey: Self.settingsExpandedKey)
            LuttySectionRegistry.open("styles.layers")
            if workspace.page != .looks { workspace.page = .looks }
            workspace.selectStyleLayer(layer.id)
        }
        Button(layer.enabled ? "Hide Layer" : "Show Layer") {
            workspace.updateStyleLayer(layer.id, (layer.enabled ? "Hide " : "Show ") + layer.name) { $0.enabled.toggle() }
        }
        Menu("Strength") {
            ForEach(Self.strengths, id: \.self) { value in
                checked(value.formatted(.percent.precision(.fractionLength(0))), abs(layer.strength - value) < 0.005) {
                    workspace.updateStyleLayer(layer.id, "Set \(layer.name) Strength") { $0.strength = value }
                }
            }
        }
        Menu("Mask") {
            ForEach(StyleMaskChoice.allCases) { choice in
                if let reason = choice.unavailableReason {
                    Button {} label: {
                        Text(choice.title)
                        Text(reason)
                    }
                    .disabled(true)
                    .help(reason)
                } else {
                    checked(choice.title, layer.maskChoice == choice) {
                        workspace.setStyleLayerMaskChoice(layer.id, to: choice)
                    }
                }
            }
            if layer.mask != .whole {
                Divider()
                checked("Invert Mask", layer.maskInverted) {
                    workspace.setStyleLayerMaskInverted(layer.id, !layer.maskInverted)
                }
            }
        }
        if layer.mask.usesBrush {
            Button(layer.mask == .inverseBrush
                   ? (layer.isAdjustmentLayer ? "Brush Out Adjustment" : "Brush Out Style")
                   : "Paint on Picture") {
                workspace.startBrushing(layer.id)
            }
            .disabled(!layer.enabled || !layer.hasActiveContent)
            Button("Fill Mask") {
                workspace.fillStyleLayerMask(layer.id)
            }
            .disabled(!layer.enabled || !layer.hasActiveContent)
            Button("Clear Mask") {
                workspace.clearStyleLayerMask(layer.id)
            }
            .disabled(layer.strokes.isEmpty && layer.mask != .inverseBrush)
        }
        if layer.isAdjustmentLayer, let onSaveCustomStyle {
            Button("Save as Custom Style…") {
                onSaveCustomStyle(layer)
            }
            .disabled(!layer.hasEffectiveAdjustments)
        }
        if layer.styleKey != nil && !layer.isAdjustmentLayer {
            Menu("Glow") { texture(\.glow, current: layer.texture?.glow ?? 0, name: "Glow") }
            Menu("Film Grain") { texture(\.grain, current: layer.texture?.grain ?? 0, name: "Grain") }
        }
        Divider()
        Button("Move Layer Up") { workspace.moveStyleLayer(layer.id, by: 1) }
            .disabled(workspace.grade.styleLayers.last?.id == layer.id || !inStack)
        Button("Move Layer Down") { workspace.moveStyleLayer(layer.id, by: -1) }
            .disabled(workspace.grade.styleLayers.first?.id == layer.id || !inStack)
        Divider()
        Button("Delete Layer", role: .destructive) { workspace.removeStyleLayer(layer.id) }
    }

    private var inStack: Bool { workspace.grade.styleLayers.contains { $0.id == layer.id } }

    @ViewBuilder
    private func texture(_ path: WritableKeyPath<StyleTexture, Double>, current: Double, name: String) -> some View {
        ForEach(Self.textureValues.indices, id: \.self) { index in
            let value = Self.textureValues[index]
            checked(Self.textureTitles[index], abs(current - value) < 0.005) {
                workspace.updateStyleLayer(layer.id, "Set \(layer.name) \(name)") { layer in
                    var settings = layer.texture ?? StyleTexture()
                    settings[keyPath: path] = value
                    layer.texture = settings == StyleTexture() ? nil : settings
                }
            }
        }
    }

    private func checked(_ title: String, _ selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// The context menu of a library tile: ways to use the style that keep the rest of the stack, then the adjustments
/// of each layer that uses the style. The tile's whole-frame layer appears as a section named after it, and each
/// brush layer with the style as a submenu named after that layer, so every action names its target once. Showing
/// or hiding the whole-frame layer is the layer's own Show Layer or Hide Layer item, the same as on its row.
struct StyleTileMenu: View {
    @ObservedObject var workspace: Workspace
    let look: Cube?

    var body: some View {
        if let look {
            let whole = workspace.tileStyle(look)
            let brushes = workspace.brushLayers(for: look)
            Button("Use Only \(look.title)") { workspace.useOnlyStyle(look) }
            if whole == nil {
                Button("Add \(look.title) to Stack") { workspace.activateStyleTile(look, mode: .toggle) }
            }
            Button("Brush In \(look.title)") { workspace.brushInStyle(look) }
            Button("Apply \(look.title), Then Brush Out") { workspace.brushInStyle(look, inverse: true) }
            if let whole {
                Divider()
                StyleLayerMenu(workspace: workspace, layer: whole)
            }
            if !brushes.isEmpty {
                Divider()
                ForEach(brushes) { layer in
                    Menu(StyleStackEditing.heading(layer)) {
                        StyleLayerMenu(workspace: workspace, layer: layer, showsHeading: false)
                    }
                }
            }
        } else {
            Button("Clear Style Stack") { workspace.useOnlyStyle(nil) }
                .disabled(!workspace.applyingCreativeStyles)
        }
    }
}
