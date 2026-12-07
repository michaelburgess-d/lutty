import AppKit
import LuttyCore
import SwiftUI

/// Adjustments for one style layer, shared by the layer's row in Style Layers and by its library tile's context
/// menu, so both reach the same actions for the same target. The heading names the layer and its state, so a menu
/// that lists two layers with the same style says which one each action changes.
struct StyleLayerMenu: View {
    /// Non-observing reference so open context menus and their nested submenus (`Strength`, `Mask`,
    /// `Glow`, `Film Grain`) never tear down or flicker when hover previews cancel or video plays (`IDEAS #4`).
    let workspace: Workspace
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
        if layer.isLocalMask {
            Button("Edit Mask") {
                if workspace.page != .looks { workspace.page = .looks }
                workspace.drillIntoLocalMask(layer.id)
                LuttySectionRegistry.open("styles.mask")
            }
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
                let title = choice.title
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
            let reusableMasks = workspace.grade.styleLayers.filter {
                $0.id != layer.id && $0.mask == .smart && $0.smartMask != nil
            }
            if !reusableMasks.isEmpty {
                Divider()
                Menu("Reuse Mask from Layer…") {
                    ForEach(reusableMasks) { other in
                        Button(other.name) {
                            workspace.reuseSmartMask(from: other.id, to: layer.id)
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
            let paintAvailability = ActionAvailability.when(
                layer.enabled && layer.hasActiveContent,
                item: "Paint on Picture",
                requirement: !layer.enabled ? "show this layer first" : "choose a style or adjust a slider first"
            )
            let paintLabel = layer.mask == .inverseBrush
                ? (layer.isAdjustmentLayer ? "Brush Out Adjustment" : "Brush Out Style")
                : "Paint on Picture"
            Button(paintAvailability.inlineLabel(paintLabel)) {
                // Universal polarity: "Brush Out" starts in Erase (hides); "Paint" starts revealing.
                workspace.styleBrush.erases = (layer.mask == .inverseBrush)
                workspace.startBrushing(layer.id)
            }
            .disabled(paintAvailability.isDisabled)
            .help(paintAvailability.menuHelpTag ?? "Paint this layer onto the picture.")

            Button(paintAvailability.inlineLabel("Fill Mask")) {
                workspace.fillStyleLayerMask(layer.id)
                workspace.styleBrush.erases = true
            }
            .disabled(paintAvailability.isDisabled)
            .help(paintAvailability.menuHelpTag ?? "Fill the whole frame with this layer so you can brush it out.")

            let clearAvailability = ActionAvailability.when(
                !(layer.strokes.isEmpty && layer.mask != .inverseBrush),
                item: "Clear Mask",
                requirement: "no brush strokes yet"
            )
            Button(clearAvailability.inlineLabel("Clear Mask")) {
                workspace.clearStyleLayerMask(layer.id)
            }
            .disabled(clearAvailability.isDisabled)
            .help(clearAvailability.menuHelpTag ?? "Clear all brush strokes and reset this mask to empty.")
        }
        if let onSaveCustomStyle {
            let saveAvailability = ActionAvailability.when(
                layer.hasActiveContent,
                item: "Save as Custom Style…",
                requirement: "choose a style or move a slider first"
            )
            Button(saveAvailability.inlineLabel("Save as Custom Style…")) {
                onSaveCustomStyle(layer)
            }
            .disabled(saveAvailability.isDisabled)
            .help(saveAvailability.menuHelpTag ?? "Save this layer's look, texture and adjustments to Style Library.")
        }
        if layer.styleKey != nil {
            Menu("Glow") { texture(\.glow, current: layer.texture?.glow ?? 0, name: "Glow") }
            Menu("Film Grain") { texture(\.grain, current: layer.texture?.grain ?? 0, name: "Grain") }
        }
        Divider()
        let moveUpAvailability = ActionAvailability.when(
            workspace.grade.styleLayers.last?.id != layer.id && inStack,
            item: "Move Layer Up",
            requirement: "already at top"
        )
        Button(moveUpAvailability.inlineLabel("Move Layer Up")) { workspace.moveStyleLayer(layer.id, by: 1) }
            .disabled(moveUpAvailability.isDisabled)
            .help(moveUpAvailability.menuHelpTag ?? "Move this layer higher in the stack.")
        let moveDownAvailability = ActionAvailability.when(
            workspace.grade.styleLayers.first?.id != layer.id && inStack,
            item: "Move Layer Down",
            requirement: "already at bottom"
        )
        Button(moveDownAvailability.inlineLabel("Move Layer Down")) { workspace.moveStyleLayer(layer.id, by: -1) }
            .disabled(moveDownAvailability.isDisabled)
            .help(moveDownAvailability.menuHelpTag ?? "Move this layer lower in the stack.")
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

    private enum NativeTextureChannel: Sendable {
        case glow
        case grain
    }

    /// Builds a native AppKit `NSMenu` for one style layer, matching the SwiftUI `StyleLayerMenu` actions,
    /// submenus (`Strength`, `Mask`, `Glow`, `Film Grain`), checkmarks, and disabled-reason tooltips (`IDEAS #4`).
    @MainActor
    static func nsMenu(
        workspace: Workspace,
        layer: StyleLayerDecision,
        showsHeading: Bool = true,
        onSaveCustomStyle: (@MainActor (StyleLayerDecision) -> Void)? = nil
    ) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: layer.name)
        populate(
            menu,
            workspace: workspace,
            layer: layer,
            showsHeading: showsHeading,
            onSaveCustomStyle: onSaveCustomStyle
        )
        LuttyNativeMenu.trimTrailingSeparators(in: menu)
        return menu
    }

    @MainActor
    static func populate(
        _ menu: NSMenu,
        workspace: Workspace,
        layer: StyleLayerDecision,
        showsHeading: Bool = true,
        onSaveCustomStyle: (@MainActor (StyleLayerDecision) -> Void)? = nil
    ) {
        if showsHeading {
            LuttyNativeMenu.addSectionHeader(to: menu, title: StyleStackEditing.heading(layer))
        }

        let layerID = layer.id
        let layerName = layer.name

        if layer.isLocalMask {
            LuttyNativeMenu.addItem(to: menu, title: "Edit Mask") {
                if workspace.page != .looks { workspace.page = .looks }
                workspace.drillIntoLocalMask(layerID)
                LuttySectionRegistry.open("styles.mask")
            }
        }

        let isEnabled = layer.enabled
        LuttyNativeMenu.addItem(to: menu, title: isEnabled ? "Hide Layer" : "Show Layer") {
            workspace.updateStyleLayer(layerID, (isEnabled ? "Hide " : "Show ") + layerName) { $0.enabled.toggle() }
        }

        LuttyNativeMenu.addSubmenu(to: menu, title: "Strength") { submenu in
            for value in Self.strengths {
                LuttyNativeMenu.addItem(
                    to: submenu,
                    title: value.formatted(.percent.precision(.fractionLength(0))),
                    checked: abs(layer.strength - value) < 0.005
                ) {
                    workspace.updateStyleLayer(layerID, "Set \(layerName) Strength") { $0.strength = value }
                }
            }
        }

        LuttyNativeMenu.addSubmenu(to: menu, title: "Mask") { submenu in
            let cameraMattes = workspace.smartMaskSession.availableCameraMattes.filter(\.isCameraAuxiliary)
            let isCameraMatte = layer.mask == .smart && layer.smartMask?.kind.isCameraAuxiliary == true
            for choice in StyleMaskChoice.allCases {
                let title = choice.title
                let selected = !isCameraMatte && layer.maskChoice == choice
                let symbol: String? = (choice == .depth && !selected) ? "square.3.layers.3d" : nil
                LuttyNativeMenu.addItem(to: submenu, title: title, symbol: symbol, checked: selected) {
                    workspace.setStyleLayerMaskChoice(layerID, to: choice)
                }
            }
            if !cameraMattes.isEmpty {
                LuttyNativeMenu.addSeparator(to: submenu)
                LuttyNativeMenu.addSectionHeader(to: submenu, title: "From Camera")
                for kind in cameraMattes {
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: "\(kind.title) (Camera)",
                        checked: layer.mask == .smart && layer.smartMask?.kind == kind
                    ) {
                        workspace.setStyleLayerSmartMaskKind(layerID, to: kind)
                    }
                }
            }
            let reusableMasks = workspace.grade.styleLayers.filter {
                $0.id != layerID && $0.mask == .smart && $0.smartMask != nil
            }
            if !reusableMasks.isEmpty {
                LuttyNativeMenu.addSeparator(to: submenu)
                LuttyNativeMenu.addSubmenu(to: submenu, title: "Reuse Mask from Layer…") { reuseMenu in
                    for other in reusableMasks {
                        LuttyNativeMenu.addItem(to: reuseMenu, title: other.name) {
                            workspace.reuseSmartMask(from: other.id, to: layerID)
                        }
                    }
                }
            }
            if layer.mask != .whole {
                LuttyNativeMenu.addSeparator(to: submenu)
                let nextInverted = !layer.maskInverted
                LuttyNativeMenu.addItem(to: submenu, title: "Invert Mask", checked: layer.maskInverted) {
                    workspace.setStyleLayerMaskInverted(layerID, nextInverted)
                }
                LuttyNativeMenu.addItem(
                    to: submenu,
                    title: "Show Mask Overlay",
                    checked: workspace.smartMaskSession.overlay != .off
                ) {
                    workspace.toggleSmartMaskOverlay()
                }
                LuttyNativeMenu.addSeparator(to: submenu)
                LuttyNativeMenu.addItem(to: submenu, title: "Duplicate Layer with Inverted Mask") {
                    workspace.duplicateStyleLayerWithInvertedMask(layerID)
                }
            }
        }

        if layer.mask.usesBrush {
            let paintAvailability = ActionAvailability.when(
                layer.enabled && layer.hasActiveContent,
                item: "Paint on Picture",
                requirement: !layer.enabled ? "show this layer first" : "choose a style or adjust a slider first"
            )
            let paintLabel = layer.mask == .inverseBrush
                ? (layer.isAdjustmentLayer ? "Brush Out Adjustment" : "Brush Out Style")
                : "Paint on Picture"
            LuttyNativeMenu.addItem(
                to: menu,
                title: paintAvailability.inlineLabel(paintLabel),
                enabled: !paintAvailability.isDisabled,
                toolTip: paintAvailability.menuHelpTag ?? "Paint this layer onto the picture."
            ) {
                // Universal polarity: "Brush Out" starts in Erase (hides); "Paint" starts revealing.
                workspace.styleBrush.erases = (layer.mask == .inverseBrush)
                workspace.startBrushing(layerID)
            }

            LuttyNativeMenu.addItem(
                to: menu,
                title: paintAvailability.inlineLabel("Fill Mask"),
                enabled: !paintAvailability.isDisabled,
                toolTip: paintAvailability.menuHelpTag ?? "Fill the whole frame with this layer so you can brush it out."
            ) {
                workspace.fillStyleLayerMask(layerID)
                workspace.styleBrush.erases = true
            }

            let clearAvailability = ActionAvailability.when(
                !(layer.strokes.isEmpty && layer.mask != .inverseBrush),
                item: "Clear Mask",
                requirement: "no brush strokes yet"
            )
            LuttyNativeMenu.addItem(
                to: menu,
                title: clearAvailability.inlineLabel("Clear Mask"),
                enabled: !clearAvailability.isDisabled,
                toolTip: clearAvailability.menuHelpTag ?? "Clear all brush strokes and reset this mask to empty."
            ) {
                workspace.clearStyleLayerMask(layerID)
            }
        }

        if let onSaveCustomStyle {
            let saveAvailability = ActionAvailability.when(
                layer.hasActiveContent,
                item: "Save as Custom Style…",
                requirement: "choose a style or move a slider first"
            )
            LuttyNativeMenu.addItem(
                to: menu,
                title: saveAvailability.inlineLabel("Save as Custom Style…"),
                enabled: !saveAvailability.isDisabled,
                toolTip: saveAvailability.menuHelpTag ?? "Save this layer's look, texture and adjustments to Style Library."
            ) {
                onSaveCustomStyle(layer)
            }
        }

        if layer.styleKey != nil {
            LuttyNativeMenu.addSubmenu(to: menu, title: "Glow") { submenu in
                addNativeTextureItems(
                    to: submenu,
                    workspace: workspace,
                    layerID: layerID,
                    layerName: layerName,
                    channel: .glow,
                    current: layer.texture?.glow ?? 0,
                    name: "Glow"
                )
            }
            LuttyNativeMenu.addSubmenu(to: menu, title: "Film Grain") { submenu in
                addNativeTextureItems(
                    to: submenu,
                    workspace: workspace,
                    layerID: layerID,
                    layerName: layerName,
                    channel: .grain,
                    current: layer.texture?.grain ?? 0,
                    name: "Grain"
                )
            }
        }

        LuttyNativeMenu.addSeparator(to: menu)
        let isInStack = workspace.grade.styleLayers.contains { $0.id == layerID }
        let moveUpAvailability = ActionAvailability.when(
            workspace.grade.styleLayers.last?.id != layerID && isInStack,
            item: "Move Layer Up",
            requirement: "already at top"
        )
        LuttyNativeMenu.addItem(
            to: menu,
            title: moveUpAvailability.inlineLabel("Move Layer Up"),
            enabled: !moveUpAvailability.isDisabled,
            toolTip: moveUpAvailability.menuHelpTag ?? "Move this layer higher in the stack."
        ) {
            workspace.moveStyleLayer(layerID, by: 1)
        }

        let moveDownAvailability = ActionAvailability.when(
            workspace.grade.styleLayers.first?.id != layerID && isInStack,
            item: "Move Layer Down",
            requirement: "already at bottom"
        )
        LuttyNativeMenu.addItem(
            to: menu,
            title: moveDownAvailability.inlineLabel("Move Layer Down"),
            enabled: !moveDownAvailability.isDisabled,
            toolTip: moveDownAvailability.menuHelpTag ?? "Move this layer lower in the stack."
        ) {
            workspace.moveStyleLayer(layerID, by: -1)
        }

        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Delete Layer", symbol: "trash") {
            workspace.removeStyleLayer(layerID)
        }
    }

    @MainActor
    private static func addNativeTextureItems(
        to submenu: NSMenu,
        workspace: Workspace,
        layerID: UUID,
        layerName: String,
        channel: NativeTextureChannel,
        current: Double,
        name: String
    ) {
        for index in Self.textureValues.indices {
            let value = Self.textureValues[index]
            LuttyNativeMenu.addItem(
                to: submenu,
                title: Self.textureTitles[index],
                checked: abs(current - value) < 0.005
            ) {
                workspace.updateStyleLayer(layerID, "Set \(layerName) \(name)") { target in
                    var settings = target.texture ?? StyleTexture()
                    switch channel {
                    case .glow: settings.glow = value
                    case .grain: settings.grain = value
                    }
                    target.texture = settings == StyleTexture() ? nil : settings
                }
            }
        }
    }
}

/// The context menu of a library tile: ways to use the style that keep the rest of the stack, then the adjustments
/// of each layer that uses the style. The tile's whole-frame layer appears as a section named after it, and each
/// brush layer with the style as a submenu named after that layer, so every action names its target once. Showing
/// or hiding the whole-frame layer is the layer's own Show Layer or Hide Layer item, the same as on its row.
struct StyleTileMenu: View {
    /// Non-observing reference so moving the pointer from a style tile onto its context menu (which cancels
    /// `StyleTileHoverController` and mutates `workspace`) never collapses open submenus (`IDEAS #4`).
    let workspace: Workspace
    let look: Cube?

    var body: some View {
        let counts = workspace.fileScopeCounts
        let hasOtherSelected = workspace.selectedTargets.contains { $0 != workspace.selection }
        let applySelectedTitle = "Apply to \(FileScopeLabel.selectedFiles(counts.selected))"
        let applySelectedAvailability = ActionAvailability.when(
            hasOtherSelected,
            item: applySelectedTitle,
            requirement: "select another file; this one is the source"
        )

        if let drilled = workspace.drilledLocalMaskLayer {
            if let look {
                Button("Apply \(look.title) to \(drilled.name)") {
                    workspace.activateStyleTileFromLibrary(look, mode: .only)
                }
            } else {
                let clearAvailability = ActionAvailability.when(
                    drilled.styleKey != nil || drilled.texture != nil,
                    item: "Remove Style from \(drilled.name)",
                    requirement: "no style applied to this mask"
                )
                Button(clearAvailability.inlineLabel("Remove Style from \(drilled.name)")) {
                    workspace.activateStyleTileFromLibrary(nil, mode: .only)
                }
                .disabled(clearAvailability.isDisabled)
                .help(clearAvailability.menuHelpTag ?? "Remove the style from \(drilled.name) while keeping its mask and adjustments.")
            }
        } else if let look {
            let whole = workspace.tileStyle(look)
            let brushes = workspace.brushLayers(for: look)
            Button("Use Only \(look.title)") {
                workspace.endBrushing()
                workspace.activateStyleTileFromLibrary(look, mode: .only)
            }
            if whole == nil {
                Button("Stack on Base Look") {
                    workspace.stackBaseLook(look)
                }
            }
            Button("Brush In \(look.title)") { workspace.brushInStyle(look) }
            Button("Apply \(look.title), Then Brush Out") { workspace.brushInStyle(look, inverse: true) }
            Divider()
            Button(applySelectedAvailability.inlineLabel(applySelectedTitle)) {
                workspace.endBrushing()
                workspace.activateStyleTileFromLibrary(look, mode: .only)
                workspace.applySingleLook(look, to: workspace.selectedTargets)
            }
            .disabled(applySelectedAvailability.isDisabled)
            .help(applySelectedAvailability.menuHelpTag ?? "Apply only \(look.title) to this file and the selected files, keeping their Local Masks and Normalise Source settings.")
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
            let clearAvailability = ActionAvailability.when(
                !workspace.baseLookLayers.isEmpty,
                item: "Clear Base Looks",
                requirement: "no whole-frame looks applied"
            )
            Button(clearAvailability.inlineLabel("Clear Base Looks")) {
                workspace.endBrushing()
                workspace.activateStyleTileFromLibrary(nil, mode: .only)
            }
            .disabled(clearAvailability.isDisabled)
            .help(clearAvailability.menuHelpTag ?? "Remove whole-frame creative looks while keeping Local Masks intact.")
        }
    }

    /// Builds a native AppKit `NSMenu` for a Style Library tile so submenus (`Strength`, `Mask`, `Glow`,
    /// `Film Grain`, and per-brush-layer submenus) stay open when hover preview cancels or playback ticks (`IDEAS #4`).
    @MainActor
    static func nsMenu(workspace: Workspace, look: Cube?) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: look?.title ?? "Original")
        let counts = workspace.fileScopeCounts
        let hasOtherSelected = workspace.selectedTargets.contains { $0 != workspace.selection }
        let applySelectedTitle = "Apply to \(FileScopeLabel.selectedFiles(counts.selected))"
        let applySelectedAvailability = ActionAvailability.when(
            hasOtherSelected,
            item: applySelectedTitle,
            requirement: "select another file; this one is the source"
        )

        if let drilled = workspace.drilledLocalMaskLayer {
            if let look {
                LuttyNativeMenu.addItem(to: menu, title: "Apply \(look.title) to \(drilled.name)") {
                    workspace.activateStyleTileFromLibrary(look, mode: .only)
                }
            } else {
                let clearAvailability = ActionAvailability.when(
                    drilled.styleKey != nil || drilled.texture != nil,
                    item: "Remove Style from \(drilled.name)",
                    requirement: "no style applied to this mask"
                )
                LuttyNativeMenu.addItem(
                    to: menu,
                    title: clearAvailability.inlineLabel("Remove Style from \(drilled.name)"),
                    enabled: !clearAvailability.isDisabled,
                    toolTip: clearAvailability.menuHelpTag
                        ?? "Remove the style from \(drilled.name) while keeping its mask and adjustments."
                ) {
                    workspace.activateStyleTileFromLibrary(nil, mode: .only)
                }
            }
        } else if let look {
            let whole = workspace.tileStyle(look)
            let brushes = workspace.brushLayers(for: look)

            LuttyNativeMenu.addItem(to: menu, title: "Use Only \(look.title)") {
                workspace.endBrushing()
                workspace.activateStyleTileFromLibrary(look, mode: .only)
            }
            if whole == nil {
                LuttyNativeMenu.addItem(to: menu, title: "Stack on Base Look") {
                    workspace.stackBaseLook(look)
                }
            }
            LuttyNativeMenu.addItem(to: menu, title: "Brush In \(look.title)") {
                workspace.brushInStyle(look)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Apply \(look.title), Then Brush Out") {
                workspace.brushInStyle(look, inverse: true)
            }

            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(
                to: menu,
                title: applySelectedAvailability.inlineLabel(applySelectedTitle),
                enabled: !applySelectedAvailability.isDisabled,
                toolTip: applySelectedAvailability.menuHelpTag
                    ?? "Apply only \(look.title) to this file and the selected files, keeping their Local Masks and Normalise Source settings."
            ) {
                workspace.endBrushing()
                workspace.activateStyleTileFromLibrary(look, mode: .only)
                workspace.applySingleLook(look, to: workspace.selectedTargets)
            }

            if let whole {
                LuttyNativeMenu.addSeparator(to: menu)
                StyleLayerMenu.populate(menu, workspace: workspace, layer: whole, showsHeading: true)
            }
            if !brushes.isEmpty {
                LuttyNativeMenu.addSeparator(to: menu)
                for layer in brushes {
                    LuttyNativeMenu.addSubmenu(to: menu, title: StyleStackEditing.heading(layer)) { submenu in
                        StyleLayerMenu.populate(submenu, workspace: workspace, layer: layer, showsHeading: false)
                    }
                }
            }
        } else {
            let clearAvailability = ActionAvailability.when(
                !workspace.baseLookLayers.isEmpty,
                item: "Clear Base Looks",
                requirement: "no whole-frame looks applied"
            )
            LuttyNativeMenu.addItem(
                to: menu,
                title: clearAvailability.inlineLabel("Clear Base Looks"),
                enabled: !clearAvailability.isDisabled,
                toolTip: clearAvailability.menuHelpTag
                    ?? "Remove whole-frame creative looks while keeping Local Masks intact."
            ) {
                workspace.endBrushing()
                workspace.activateStyleTileFromLibrary(nil, mode: .only)
            }
        }
        LuttyNativeMenu.trimTrailingSeparators(in: menu)
        return menu
    }
}

/// SwiftUI smart-mask quick actions menu used by `SmartMaskOverlay` right-click.
struct StyleMaskQuickActionsMenu: View {
    /// Non-observing reference so smart-mask progress or playback ticks never rebuild the open menu (`IDEAS #4`).
    let workspace: Workspace
    let layer: StyleLayerDecision
    /// When right-clicking a detected object box in `SmartMaskOverlay`, offers `New Layer for Object…`.
    var detectedObject: DetectedObject? = nil

    var body: some View {
        let isCameraMatte = layer.mask == .smart && layer.smartMask?.kind.isCameraAuxiliary == true
        let isObjectBound = layer.mask == .smart && layer.smartMask?.kind == .object
            && !(layer.smartMask?.objectTrack?.keyframes.isEmpty ?? true)
        let isTracking = workspace.smartMaskSession.trackingProgress[layer.id] != nil
        let isDetecting = workspace.smartMaskSession.isDetectingObjects
        let maskRequiredReason = "Choose a Subject, Person, Object, Depth, or Brush mask first."
        let objectRequiredReason = isTracking
            ? "Wait for object tracking to finish."
            : "Bind an object mask on this layer first."
        let cameraMattes = workspace.smartMaskSession.availableCameraMattes.filter(\.isCameraAuxiliary)
        let reusableMasks = workspace.grade.styleLayers.filter {
            $0.id != layer.id && $0.mask == .smart && $0.smartMask != nil
        }
        if let detected = detectedObject {
            Button("New Layer for Object…") {
                workspace.newLayerForObject(detected)
            }
            .help("Create a new layer pre-bound to \(detected.label).")
            Divider()
        }
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .whole)
        } label: {
            if !isCameraMatte && layer.maskChoice == .whole {
                Label("Whole Frame", systemImage: "checkmark")
            } else {
                Text("Whole Frame")
            }
        }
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
                Label("Click", systemImage: "checkmark")
            } else {
                Text("Click")
            }
        }
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .object)
        } label: {
            if !isCameraMatte && layer.maskChoice == .object {
                Label("Find Objects", systemImage: "checkmark")
            } else {
                Text("Find Objects")
            }
        }
        .disabled(workspace.selection == nil || isDetecting)
        .help(isDetecting ? "Finding objects in this frame…" : "Find the objects in this frame so you can pick one.")
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .depth)
        } label: {
            if !isCameraMatte && layer.maskChoice == .depth {
                Label("Mask Depth", systemImage: "checkmark")
            } else {
                Label("Mask Depth", systemImage: "square.3.layers.3d")
            }
        }
        Button {
            workspace.setStyleLayerMaskChoice(layer.id, to: .brush)
        } label: {
            if !isCameraMatte && layer.maskChoice == .brush {
                Label("Brush", systemImage: "checkmark")
            } else {
                Text("Brush")
            }
        }
        if !cameraMattes.isEmpty {
            Divider()
            Section("From Camera") {
                ForEach(cameraMattes, id: \.rawValue) { kind in
                    Button {
                        workspace.setStyleLayerSmartMaskKind(layer.id, to: kind)
                    } label: {
                        if layer.mask == .smart && layer.smartMask?.kind == kind {
                            Label("\(kind.title) (Camera)", systemImage: "checkmark")
                        } else {
                            Text("\(kind.title) (Camera)")
                        }
                    }
                }
            }
        }
        if workspace.isVideo {
            Divider()
            Button("Track Object") {
                workspace.trackObjectMask(
                    layerID: layer.id,
                    scope: .segment,
                    forceRetrack: workspace.isSmartMaskTracked(layer.id)
                )
            }
            .disabled(!isObjectBound || isTracking)
            .help(isObjectBound && !isTracking ? "Follow this object across frames until the next cut." : objectRequiredReason)
            Button("Correct Track Here") {
                workspace.correctObjectTrackHere(layer.id)
            }
            .disabled(!isObjectBound || isTracking)
            .help(isObjectBound && !isTracking ? "Click the object on this frame to fix the track from here." : objectRequiredReason)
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
        .help(layer.mask == .whole ? maskRequiredReason : "Invert the active mask on this layer.")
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
        .help(layer.mask == .whole ? maskRequiredReason : "Show or hide the mask overlay on the preview.")
        if !reusableMasks.isEmpty {
            Menu("Reuse Mask from Layer…") {
                ForEach(reusableMasks) { other in
                    Button(other.name) {
                        workspace.reuseSmartMask(from: other.id, to: layer.id)
                    }
                }
            }
        }
        Divider()
        Button("Duplicate Layer with Inverted Mask") {
            workspace.duplicateStyleLayerWithInvertedMask(layer.id)
        }
        .disabled(layer.mask == .whole)
        .help(layer.mask == .whole ? maskRequiredReason : "Create a companion layer affecting the opposite region.")
    }
}

/// AppKit viewer context menu for Styles (`CanvasView.menu(for:)`), exposing the same smart-mask quick actions.
@MainActor
struct StyleViewerContextMenu {
    let workspace: Workspace
    let layer: StyleLayerDecision

    func nsMenu() -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "Style Mask")
        let isCameraMatte = layer.mask == .smart && layer.smartMask?.kind.isCameraAuxiliary == true
        let isObjectBound = layer.mask == .smart && layer.smartMask?.kind == .object
            && !(layer.smartMask?.objectTrack?.keyframes.isEmpty ?? true)
        let isTracking = workspace.smartMaskSession.trackingProgress[layer.id] != nil
        let isDetecting = workspace.smartMaskSession.isDetectingObjects
        let hasMask = layer.mask != .whole
        let maskRequiredReason = "Choose a Subject, Person, Object, Depth, or Brush mask first."
        let objectRequiredReason = isTracking
            ? "Wait for object tracking to finish."
            : "Bind an object mask on this layer first."

        LuttyNativeMenu.addItem(to: menu, title: "Whole Frame", checked: !isCameraMatte && layer.maskChoice == .whole) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .whole)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Mask Subject", checked: !isCameraMatte && layer.maskChoice == .subject) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .subject)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Mask Person", checked: !isCameraMatte && layer.maskChoice == .person) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .person)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Click", checked: !isCameraMatte && layer.maskChoice == .click) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .click)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Find Objects",
            checked: !isCameraMatte && layer.maskChoice == .object,
            enabled: workspace.selection != nil && !isDetecting,
            toolTip: isDetecting ? "Finding objects in this frame…" : "Find the objects in this frame so you can pick one."
        ) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .object)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Mask Depth", symbol: (!isCameraMatte && layer.maskChoice == .depth) ? nil : "square.3.layers.3d", checked: !isCameraMatte && layer.maskChoice == .depth) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .depth)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Brush", checked: !isCameraMatte && layer.maskChoice == .brush) { [workspace, id = layer.id] in
            workspace.setStyleLayerMaskChoice(id, to: .brush)
        }
        let cameraMattes = workspace.smartMaskSession.availableCameraMattes.filter(\.isCameraAuxiliary)
        if !cameraMattes.isEmpty {
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addSectionHeader(to: menu, title: "From Camera")
            for kind in cameraMattes {
                LuttyNativeMenu.addItem(
                    to: menu,
                    title: "\(kind.title) (Camera)",
                    checked: layer.mask == .smart && layer.smartMask?.kind == kind
                ) { [workspace, id = layer.id] in
                    workspace.setStyleLayerSmartMaskKind(id, to: kind)
                }
            }
        }
        if workspace.isVideo {
            LuttyNativeMenu.addSeparator(to: menu)
            let canTrackOrCorrect = isObjectBound && !isTracking
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Track Object",
                enabled: canTrackOrCorrect,
                toolTip: canTrackOrCorrect ? "Follow this object across frames until the next cut." : objectRequiredReason
            ) { [workspace, id = layer.id] in
                workspace.trackObjectMask(
                    layerID: id,
                    scope: .segment,
                    forceRetrack: workspace.isSmartMaskTracked(id)
                )
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Correct Track Here",
                enabled: canTrackOrCorrect,
                toolTip: canTrackOrCorrect ? "Click the object on this frame to fix the track from here." : objectRequiredReason
            ) { [workspace, id = layer.id] in
                workspace.correctObjectTrackHere(id)
            }
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Invert Mask", checked: layer.maskInverted, enabled: hasMask,
                                toolTip: hasMask ? nil : maskRequiredReason) { [workspace, id = layer.id, inverted = !layer.maskInverted] in
            workspace.setStyleLayerMaskInverted(id, inverted)
        }
        LuttyNativeMenu.addItem(to: menu, title: "Show Mask Overlay", checked: workspace.smartMaskSession.overlay != .off, enabled: hasMask,
                                toolTip: hasMask ? nil : maskRequiredReason) { [workspace] in
            workspace.toggleSmartMaskOverlay()
        }
        let reusableMasks = workspace.grade.styleLayers.filter {
            $0.id != layer.id && $0.mask == .smart && $0.smartMask != nil
        }
        if !reusableMasks.isEmpty {
            LuttyNativeMenu.addSubmenu(to: menu, title: "Reuse Mask from Layer…") { reuseMenu in
                for other in reusableMasks {
                    LuttyNativeMenu.addItem(to: reuseMenu, title: other.name) { [workspace, id = layer.id] in
                        workspace.reuseSmartMask(from: other.id, to: id)
                    }
                }
            }
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Duplicate Layer with Inverted Mask", enabled: hasMask,
                                toolTip: hasMask ? nil : maskRequiredReason) { [workspace, id = layer.id] in
            workspace.duplicateStyleLayerWithInvertedMask(id)
        }
        return menu
    }
}

// MARK: - Native AppKit Context Menu Builder & Presenter (IDEAS #4)

/// Builds native AppKit `NSMenu` hierarchies on right-click / Control-click so context menus and nested
/// submenus never flicker, collapse, or tear down when SwiftUI views re-render during playback, hover,
/// live capture preview, or thumbnail loading (`IDEAS #4`).
@MainActor
enum LuttyNativeMenu {
    static func menu(title: String = "") -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        return menu
    }

    @discardableResult
    static func addItem(
        to menu: NSMenu,
        title: String,
        symbol: String? = nil,
        checked: Bool = false,
        enabled: Bool = true,
        toolTip: String? = nil,
        action: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let handler = ActionHandler(action)
        let item = NSMenuItem(title: title, action: #selector(ActionHandler.run), keyEquivalent: "")
        item.target = handler
        item.representedObject = handler
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        item.toolTip = toolTip
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        menu.addItem(item)
        return item
    }

    static func addSectionHeader(to menu: NSMenu, title: String) {
        menu.addItem(NSMenuItem.sectionHeader(title: title))
    }

    static func addSeparator(to menu: NSMenu) {
        guard let last = menu.items.last, !last.isSeparatorItem else { return }
        menu.addItem(.separator())
    }

    static func trimTrailingSeparators(in menu: NSMenu) {
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
    }

    @discardableResult
    static func addSubmenu(
        to menu: NSMenu,
        title: String,
        symbol: String? = nil,
        enabled: Bool = true,
        toolTip: String? = nil,
        build: (NSMenu) -> Void
    ) -> NSMenuItem {
        let submenu = Self.menu(title: title)
        build(submenu)
        trimTrailingSeparators(in: submenu)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = enabled && !submenu.items.isEmpty
        item.toolTip = toolTip
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        item.submenu = submenu
        menu.addItem(item)
        return item
    }

    @MainActor
    final class ActionHandler: NSObject {
        private let perform: @MainActor () -> Void
        init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
        @objc func run() { perform() }
    }
}

/// Transparent AppKit overlay that intercepts ONLY right-mouse-down and Control+left-mouse-down events
/// (passing all left clicks, drags, hovers, and scrolls straight through to SwiftUI) to present a stable,
/// snapshot-built `NSMenu` (`IDEAS #4`).
struct LuttyNativeContextMenuOverlay: NSViewRepresentable {
    var isEnabled: Bool = true
    var hitTest: ((CGPoint, CGSize) -> Bool)? = nil
    var onOpen: (@MainActor () -> Void)? = nil
    let makeMenu: @MainActor () -> NSMenu?

    func makeNSView(context: Context) -> ContextMenuSurface {
        let view = ContextMenuSurface()
        view.setAccessibilityElement(false)
        update(view)
        return view
    }

    func updateNSView(_ nsView: ContextMenuSurface, context: Context) {
        update(nsView)
    }

    private func update(_ view: ContextMenuSurface) {
        view.isMenuEnabled = isEnabled
        view.customHitTest = hitTest
        view.onOpen = onOpen
        view.makeMenu = makeMenu
    }

    final class ContextMenuSurface: NSView {
        var isMenuEnabled = true
        var customHitTest: ((CGPoint, CGSize) -> Bool)?
        var onOpen: (@MainActor () -> Void)?
        var makeMenu: (@MainActor () -> NSMenu?)?
        /// Prevents `super.rightMouseDown` / `super.mouseDown` from re-invoking `menu(for:)` for the
        /// exact same event after `presentContextMenu(for:)` already got `nil` or an empty menu.
        private var suppressedMenuEventNumber: Int?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isMenuEnabled, let event = NSApp.currentEvent else { return nil }
            let isContextClick = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            guard isContextClick else { return nil }
            guard let hit = super.hitTest(point) else { return nil }
            if let customHitTest {
                let local = convert(point, from: superview)
                guard customHitTest(local, bounds.size) else { return nil }
            }
            return hit
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard isMenuEnabled, suppressedMenuEventNumber != event.eventNumber else { return nil }
            return buildMenu()
        }

        override func rightMouseDown(with event: NSEvent) {
            if presentContextMenu(for: event) { return }
            suppressedMenuEventNumber = event.eventNumber
            defer { suppressedMenuEventNumber = nil }
            super.rightMouseDown(with: event)
        }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                if presentContextMenu(for: event) { return }
                suppressedMenuEventNumber = event.eventNumber
                defer { suppressedMenuEventNumber = nil }
                super.mouseDown(with: event)
                return
            }
            super.mouseDown(with: event)
        }

        private func buildMenu() -> NSMenu? {
            guard isMenuEnabled else { return nil }
            onOpen?()
            guard let menu = makeMenu?() else { return nil }
            LuttyNativeMenu.trimTrailingSeparators(in: menu)
            return menu.items.isEmpty ? nil : menu
        }

        private func presentContextMenu(for event: NSEvent) -> Bool {
            guard let menu = buildMenu(), !menu.items.isEmpty else { return false }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return true
        }
    }
}

extension View {
    /// Attaches a native AppKit `NSMenu` context menu built once on right-click / Control-click,
    /// immune to SwiftUI view re-renders while open (`IDEAS #4`).
    func luttyContextMenu(
        isEnabled: Bool = true,
        hitTest: ((CGPoint, CGSize) -> Bool)? = nil,
        onOpen: (@MainActor () -> Void)? = nil,
        makeMenu: @escaping @MainActor () -> NSMenu?
    ) -> some View {
        overlay {
            LuttyNativeContextMenuOverlay(
                isEnabled: isEnabled,
                hitTest: hitTest,
                onOpen: onOpen,
                makeMenu: makeMenu
            )
            .accessibilityHidden(true)
        }
    }
}
