import AppKit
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
            let cameraMattes = workspace.smartMaskSession.availableCameraMattes.filter(\.isCameraAuxiliary)
            let isCameraMatte = layer.mask == .smart && layer.smartMask?.kind.isCameraAuxiliary == true
            ForEach(StyleMaskChoice.allCases) { choice in
                let title = choice == .click ? "Select Object…" : choice.title
                let selected = !isCameraMatte && layer.maskChoice == choice
                if choice == .depth {
                    Button {
                        workspace.setStyleLayerMaskChoice(layer.id, to: choice)
                    } label: {
                        Label(title, systemImage: selected ? "checkmark" : "square.3.layers.3d")
                    }
                } else {
                    checked(title, selected) {
                        workspace.setStyleLayerMaskChoice(layer.id, to: choice)
                    }
                }
            }
            if !cameraMattes.isEmpty {
                Divider()
                Section("From Camera") {
                    ForEach(cameraMattes, id: \.rawValue) { kind in
                        checked("\(kind.title) (Camera)", layer.mask == .smart && layer.smartMask?.kind == kind) {
                            workspace.setStyleLayerSmartMaskKind(layer.id, to: kind)
                        }
                    }
                }
            }
            if layer.mask != .whole {
                Divider()
                checked("Invert Mask", layer.maskInverted) {
                    workspace.setStyleLayerMaskInverted(layer.id, !layer.maskInverted)
                }
                checked("Show Mask Overlay", workspace.smartMaskSession.overlay != .off) {
                    workspace.toggleSmartMaskOverlay()
                }
                Divider()
                Button("Duplicate Layer with Inverted Mask") {
                    workspace.duplicateStyleLayerWithInvertedMask(layer.id)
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
        if layer.mask != .whole {
            Button("Duplicate Layer with Inverted Mask") {
                workspace.duplicateStyleLayerWithInvertedMask(layer.id)
            }
        }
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

/// SwiftUI smart-mask quick actions menu used by `SmartMaskOverlay` right-click.
struct StyleMaskQuickActionsMenu: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision

    var body: some View {
        let isCameraMatte = layer.mask == .smart && layer.smartMask?.kind.isCameraAuxiliary == true
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .subject)
        } label: {
            if !isCameraMatte && layer.maskChoice == .subject {
                Label("Mask Subject", systemImage: "checkmark")
            } else {
                Text("Mask Subject")
            }
        }
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .person)
        } label: {
            if !isCameraMatte && layer.maskChoice == .person {
                Label("Mask Person", systemImage: "checkmark")
            } else {
                Text("Mask Person")
            }
        }
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .click)
        } label: {
            if !isCameraMatte && layer.maskChoice == .click {
                Label("Select Object…", systemImage: "checkmark")
            } else {
                Text("Select Object…")
            }
        }
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .depth)
        } label: {
            if !isCameraMatte && layer.maskChoice == .depth {
                Label("Mask Depth", systemImage: "checkmark")
            } else {
                Label("Mask Depth", systemImage: "square.3.layers.3d")
            }
        }
        Divider()
        Button {
            workspace.setStyleLayerMaskInverted(layer.id, !layer.maskInverted)
        } label: {
            if layer.maskInverted {
                Label("Invert Mask", systemImage: "checkmark")
            } else {
                Text("Invert Mask")
            }
        }
        .disabled(layer.mask == .whole)
        Button {
            workspace.toggleSmartMaskOverlay()
        } label: {
            if workspace.smartMaskSession.overlay != .off {
                Label("Show Mask Overlay", systemImage: "checkmark")
            } else {
                Text("Show Mask Overlay")
            }
        }
        .disabled(layer.mask == .whole)
        Divider()
        Button("Duplicate Layer with Inverted Mask") {
            workspace.duplicateStyleLayerWithInvertedMask(layer.id)
        }
        .disabled(layer.mask == .whole)
    }
}

/// AppKit viewer context menu for Styles (`CanvasView.menu(for:)`), exposing the same smart-mask quick actions.
@MainActor
struct StyleViewerContextMenu {
    let workspace: Workspace
    let layer: StyleLayerDecision

    func nsMenu() -> NSMenu {
        let menu = NSMenu(title: "Style Mask")
        menu.autoenablesItems = false
        let isCameraMatte = layer.mask == .smart && layer.smartMask?.kind.isCameraAuxiliary == true

        addItem(to: menu, title: "Mask Subject", checked: !isCameraMatte && layer.maskChoice == .subject) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .subject)
        }
        addItem(to: menu, title: "Mask Person", checked: !isCameraMatte && layer.maskChoice == .person) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .person)
        }
        addItem(to: menu, title: "Select Object…", checked: !isCameraMatte && layer.maskChoice == .click) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .click)
        }
        addItem(to: menu, title: "Mask Depth", checked: !isCameraMatte && layer.maskChoice == .depth) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .depth)
        }
        menu.addItem(.separator())
        addItem(to: menu, title: "Invert Mask", checked: layer.maskInverted, enabled: layer.mask != .whole) { [workspace, id = layer.id, inverted = !layer.maskInverted] in
            workspace.setStyleLayerMaskInverted(id, inverted)
        }
        addItem(to: menu, title: "Show Mask Overlay", checked: workspace.smartMaskSession.overlay != .off, enabled: layer.mask != .whole) { [workspace] in
            workspace.toggleSmartMaskOverlay()
        }
        menu.addItem(.separator())
        addItem(to: menu, title: "Duplicate Layer with Inverted Mask", enabled: layer.mask != .whole) { [workspace, id = layer.id] in
            workspace.duplicateStyleLayerWithInvertedMask(id)
        }
        return menu
    }

    private func addItem(
        to menu: NSMenu,
        title: String,
        checked: Bool = false,
        enabled: Bool = true,
        action: @escaping @MainActor () -> Void
    ) {
        let handler = MenuActionHandler(action)
        let item = NSMenuItem(title: title, action: #selector(MenuActionHandler.run), keyEquivalent: "")
        item.target = handler
        item.representedObject = handler
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        menu.addItem(item)
    }

    @MainActor
    private final class MenuActionHandler: NSObject {
        let perform: @MainActor () -> Void
        init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
        @objc func run() { perform() }
    }
}
