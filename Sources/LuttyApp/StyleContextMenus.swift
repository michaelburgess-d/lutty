import LuttyCore
import SwiftUI

/// Adjustments for one style layer, shared by the layer's row in Style Layers and by its library tile's context
/// menu, so both reach the same actions for the same target.
struct StyleLayerMenu: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision

    private static let strengths = [0.25, 0.5, 0.75, 1.0]
    private static let textureTitles = ["None", "Low", "Medium", "High"]
    private static let textureValues = [0.0, 0.25, 0.5, 0.8]

    var body: some View {
        Button("Show Layer Settings") { workspace.selectStyleLayer(layer.id) }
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
            ForEach([StyleMaskMode.whole, .brush, .inverseBrush], id: \.self) { mask in
                checked(Self.maskTitle(mask), layer.mask == mask) { workspace.setStyleLayerMask(layer.id, to: mask) }
            }
        }
        if layer.mask.usesBrush {
            Button(layer.mask == .inverseBrush ? "Brush Out Style" : "Paint on Picture") {
                workspace.startBrushing(layer.id)
            }
            .disabled(!layer.enabled || layer.styleKey == nil)
            Button("Clear Mask") {
                workspace.updateStyleLayer(layer.id, "Clear \(layer.name) Mask") { $0.strokes.removeAll() }
            }
            .disabled(layer.strokes.isEmpty)
        }
        if layer.styleKey != nil {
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

    static func maskTitle(_ mask: StyleMaskMode) -> String {
        switch mask {
        case .whole: "Whole Frame"
        case .brush: "Brush"
        case .inverseBrush: "Inverse Brush"
        }
    }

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

/// The context menu of a library tile: ways to use the style that keep the rest of the stack, then the same layer
/// adjustments as the style's row in Style Layers when the stack already holds it.
struct StyleTileMenu: View {
    @ObservedObject var workspace: Workspace
    let look: Cube?

    var body: some View {
        if let look {
            let layer = workspace.tileStyle(look)
            Button("Use Only \(look.title)") { workspace.useOnlyStyle(look) }
            Button(layer == nil ? "Add to Stack" : (layer?.enabled == true ? "Hide in Stack" : "Show in Stack")) {
                workspace.activateStyleTile(look, mode: .toggle)
            }
            Button("Brush In \(look.title)") { workspace.brushInStyle(look) }
            Button("Apply \(look.title), Then Brush Out") { workspace.brushInStyle(look, inverse: true) }
            if let layer {
                Divider()
                StyleLayerMenu(workspace: workspace, layer: layer)
            }
        } else {
            Button("Clear Style Stack") { workspace.useOnlyStyle(nil) }
                .disabled(!workspace.applyingCreativeStyles)
        }
    }
}
