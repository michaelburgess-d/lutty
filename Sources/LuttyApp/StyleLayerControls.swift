import LuttyCore
import SwiftUI

struct StyleBrushSettings: Equatable {
    var enabled = false
    var radius = 0.045
    var hardness = 0.8
    var feather = 0.0
    var erases = false
}

struct StyleLayerChoice: Identifiable, Equatable {
    let id: String
    let title: String
}

struct StyleLayerControls: View {
    @Binding var layers: [StyleLayerDecision]
    @Binding var selectedID: UUID?
    @Binding var brush: StyleBrushSettings
    let choices: [StyleLayerChoice]
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// Adds a brush layer for a style above the stack and starts painting. Nil hides the menu.
    var onBrushIn: ((StyleLayerChoice) -> Void)?
    /// Creates a new neutral adjustment brush layer and starts painting.
    var onNewAdjustmentBrush: (() -> Void)? = nil
    /// Opens Move Adjustments to Brush… when Whole Image has eligible adjustments.
    var onMoveAdjustments: (() -> Void)? = nil
    /// Opens Save as Custom Style… for an adjustment layer.
    var onSaveCustomStyle: ((StyleLayerDecision) -> Void)? = nil
    /// Fills a brush layer's mask so it covers the whole frame ready to brush out.
    var onFillMask: ((UUID) -> Void)? = nil
    /// The context menu for a layer's row: the same adjustments its library tile offers.
    var rowMenu: ((StyleLayerDecision) -> AnyView)?
    var smartMasks: SmartMaskRowContext? = nil

    /// Whether the selected layer's settings are open. They also open while its brush is active, which needs them.
    @AppStorage(StyleLayerMenu.settingsExpandedKey) private var settingsExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(layers.isEmpty ? "No layers" : layers.count == 1 ? "1 layer" : "\(layers.count) layers")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .optionTooltip(
                        layers.isEmpty ? "No Layers" : layers.count == 1 ? "1 Layer" : "\(layers.count) Layers",
                        detail: "Top layer applies last."
                    )
                    .accessibilityIdentifier("lutty.styleLayers.summary")
                Spacer()
                if let onNewAdjustmentBrush {
                    LuttyIconButton(title: "New Adjustment Brush", systemImage: "slider.horizontal.below.rectangle",
                                    detail: "Create a neutral adjustment brush layer and start painting.",
                                    action: onNewAdjustmentBrush)
                }
                if let onMoveAdjustments {
                    LuttyIconButton(title: "Move Adjustments to Brush…", systemImage: "arrow.turn.down.right",
                                    detail: "Move eligible Whole Image adjustments into a brush layer below creative styles.",
                                    action: onMoveAdjustments)
                }
                if let onBrushIn {
                    LuttyIconMenu(title: "Brush In a Style", systemImage: "paintbrush.pointed",
                                  detail: "Paint another style onto part of the picture. The layers below stay as they are.") {
                        ForEach(choices) { choice in
                            Button(choice.title) { onBrushIn(choice) }
                        }
                    }
                }
                LuttyIconButton(title: "Add Layer", systemImage: "plus",
                                detail: "Add another style above the current stack.", action: addLayer)
            }
            if layers.isEmpty {
                Text("Click a style in the library to use it alone. Double-click a style to add it to the stack, "
                    + "or to hide or show its layer. Right-click a style to brush it in.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !layers.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(layers.reversed()) { layer in row(layer) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Style layers, top first")
                .accessibilityIdentifier("lutty.styleLayers.rows")
            }

            if let selectedID, let layer = layers.first(where: { $0.id == selectedID }) {
                // Painting needs the brush size and mask controls, so they stay open until the brush is off.
                LuttyDisclosure("Settings for \(layer.name)", id: "styleLayers.settings", level: .group,
                                expanded: Binding(get: { settingsExpanded || brush.enabled },
                                                  set: { settingsExpanded = $0 }),
                                locked: brush.enabled) {
                    controls(for: layer)
                }
            }
        }
    }

    /// One layer: visibility, name with its strength or hidden state and mask, and delete. Hidden layers are dimmed
    /// and say "Hidden"; brush layers show a filled brush once painted. Right-click or Control-click on the name
    /// opens the same adjustments as the style's library tile (`rowMenu`, the shared `StyleLayerMenu`).
    private func row(_ layer: StyleLayerDecision) -> some View {
        let selected = layer.id == selectedID
        let summary = StyleStackEditing.summary(layer)
        return HStack(spacing: 5) {
            Button { toggle(layer.id) } label: {
                Image(systemName: layer.enabled ? "eye" : "eye.slash").frame(width: 18, height: 20)
                    .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
            .optionTooltip(layer.enabled ? "Hide Layer" : "Show Layer",
                           detail: "Toggle the effect of \(layer.name). A hidden layer keeps its strength, mask and place.")

            // The name area is not a SwiftUI Button. A plain Button under the pointer kept a secondary click from
            // reaching a menu on the row around it, so this area takes its primary click through the same AppKit
            // surface as a style tile, which passes secondary and Control-clicks on to the menu attached here.
            // Keyboard focus, Return and Space, and the VoiceOver button and actions are kept.
            HStack(spacing: 6) {
                if layer.isAdjustmentLayer {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                Text(layer.name).lineLimit(1)
                    .foregroundStyle(selected ? LuttyTheme.accent : layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .fontWeight(selected ? .semibold : .regular)
                    .italic(!layer.enabled)
                Spacer(minLength: 4)
                if layer.mask.usesBrush {
                    let painted = layer.mask == .inverseBrush || !layer.strokes.isEmpty
                    Image(systemName: painted ? "paintbrush.pointed.fill" : "paintbrush.pointed")
                        .foregroundStyle(painted && layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                }
                Text(layer.enabled ? StyleStackEditing.percent(layer.strength) : "Hidden")
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .font(LuttyTheme.secondaryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: 5) } }
            .contentShape(Rectangle())
            .overlay {
                StyleTilePointer(single: { _ in select(layer.id) }, double: nil)
                    .accessibilityHidden(true)
            }
            .contextMenu {
                if let rowMenu { rowMenu(layer) }
            }
            .focusable()
            .onKeyPress(keys: [.return, .space]) { press in
                guard press.phase == .down else { return .ignored }
                select(layer.id)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(layer.name)
            .accessibilityValue([summary, StyleStackEditing.position(of: layer.id, in: layers)]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { select(layer.id) }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .optionTooltip(layer.name, detail: summary + ". Click for its settings, right-click for layer actions.")

            LuttyIconButton(title: "Delete \(layer.name)", systemImage: "trash",
                            detail: "Remove this layer and its mask. Undo can restore it.", role: .destructive) {
                remove(layer.id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styleLayers.row.\(layer.id.uuidString)")
    }

    private func controls(for layer: StyleLayerDecision) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                TextField("Layer name", text: binding(layer, \.name))
                layerButton("Move Layer Up", icon: "arrow.up", detail: "Apply this layer after the one above.",
                            action: { move(layer.id, by: 1) })
                    .disabled(layers.last?.id == layer.id)
                layerButton("Move Layer Down", icon: "arrow.down", detail: "Apply this layer before the one below.",
                            action: { move(layer.id, by: -1) })
                    .disabled(layers.first?.id == layer.id)
            }

            if layer.isAdjustmentLayer {
                HStack(spacing: 6) {
                    Label("Adjustment Layer", systemImage: "slider.horizontal.3")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let onSaveCustomStyle {
                        LuttyIconButton(title: "Save as Custom Style…",
                                        systemImage: "square.and.arrow.down.on.square",
                                        detail: "Save this layer’s adjustment values and RGB ranges to Style Library.",
                                        showsTitle: true) {
                            onSaveCustomStyle(layer)
                        }
                        .disabled(!layer.hasEffectiveAdjustments)
                    }
                }
            } else {
                LuttyPicker("Style", selection: styleBinding(layer), choices: styleChoices(for: layer))
            }

            LuttySlider(title: "Strength", value: binding(layer, \.strength), range: 0...1,
                        readout: layer.strength.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: StyleLayerDecision().strength, accessibilityTitle: "Layer Strength",
                        onEditingChanged: onEditingChanged)

            if layer.styleKey != nil && !layer.isAdjustmentLayer {
                LuttyDisclosure("Texture", id: "styles.layer.texture", level: .group, defaultExpanded: false) {
                    brushSlider("Glow", value: texture(layer, \.glow), range: 0...1)
                    brushSlider("Halation", value: texture(layer, \.halation), range: 0...1)
                    brushSlider("Film Grain", value: texture(layer, \.grain), range: 0...1)
                }
            }

            if let smartMasks {
                StyleLayerMaskRow(layer: layer, context: smartMasks, onEditingChanged: onEditingChanged)
            } else {
                LuttyPicker("Mask", selection: maskBinding(layer),
                            choices: [.init(.whole, "Whole Frame"), .init(.brush, "Brush"),
                                      .init(.inverseBrush, "Inverse Brush")])
            }

            if layer.mask.usesBrush || (layer.mask == .smart && (brush.enabled || !layer.strokes.isEmpty)) {
                let inverse = layer.mask == .inverseBrush
                if layer.mask.usesBrush {
                    let paintTitle = inverse
                        ? (layer.isAdjustmentLayer ? "Brush Out Adjustment" : "Brush Out Style")
                        : "Paint on Picture"
                    Toggle(paintTitle, isOn: $brush.enabled)
                        .disabled(!layer.enabled || !layer.hasActiveContent)
                }
                if brush.enabled {
                    HStack(spacing: 10) {
                        brushSlider("Brush Size", value: $brush.radius, range: 0.005...0.2,
                                    defaultValue: StyleBrushSettings().radius)
                        brushSlider("Hardness", value: $brush.hardness, range: 0...1,
                                    defaultValue: StyleBrushSettings().hardness)
                    }
                    brushSlider("Feather", value: $brush.feather, range: 0...1)
                        .optionTooltip("Feather", detail: "Extend new strokes past the brush size with a soft edge.")
                    Toggle(inverse ? (layer.isAdjustmentLayer ? "Restore Adjustment" : "Restore Style") : "Erase",
                           isOn: $brush.erases)
                }
                HStack(spacing: 6) {
                    LuttyIconButton(title: "Undo Stroke", systemImage: "arrow.uturn.backward", shortcut: .undoStroke) {
                        update(layer.id) { _ = $0.strokes.popLast() }
                    }
                    .disabled(layer.strokes.isEmpty)
                    LuttyIconButton(title: layer.mask == .smart ? "Clear Brush Strokes" : "Clear Mask", systemImage: "eraser") {
                        update(layer.id) {
                            $0.strokes.removeAll()
                            if $0.mask == .inverseBrush { $0.mask = .brush }
                        }
                    }
                    .disabled(layer.mask == .smart ? layer.strokes.isEmpty : (layer.strokes.isEmpty && layer.mask != .inverseBrush))
                    if layer.mask.usesBrush {
                        LuttyIconButton(title: "Fill Mask", systemImage: "square.fill",
                                        detail: "Fill the entire frame with this layer so you can brush it out.",
                                        showsTitle: true) {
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
                        }
                        .disabled(!layer.enabled || !layer.hasActiveContent)
                    }
                }
            }
        }
    }

    private func brushSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                             defaultValue: Double = 0) -> some View {
        LuttySlider(title: title, value: value, range: range,
                    readout: value.wrappedValue.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: defaultValue, onEditingChanged: onEditingChanged)
    }

    private func layerButton(_ title: String, icon: String, detail: String,
                             action: @escaping () -> Void) -> some View {
        LuttyIconButton(title: title, systemImage: icon, detail: detail, action: action)
    }

    private func styleChoices(for layer: StyleLayerDecision) -> [LuttyChoice<String?>] {
        var options: [LuttyChoice<String?>] = [.init(nil, "None")]
        if let key = layer.styleKey, !choices.contains(where: { $0.id == key }) {
            options.append(.init(key, URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent))
        }
        return options + choices.map { .init($0.id, $0.title) }
    }

    private func addLayer() {
        let usedNames = Set(layers.map(\.name))
        var number = layers.count + 1
        while usedNames.contains("Layer \(number)") { number += 1 }
        let new = StyleLayerDecision(name: "Layer \(number)")
        layers.append(new)
        select(new.id)
        settingsExpanded = true
    }

    private func select(_ id: UUID?) {
        if selectedID != id { brush.enabled = false }
        selectedID = id
    }

    private func toggle(_ id: UUID) {
        update(id) { $0.enabled.toggle() }
        if id == selectedID, layers.first(where: { $0.id == id })?.enabled == false { brush.enabled = false }
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = layers.firstIndex(where: { $0.id == id }), layers.indices.contains(index + offset) else {
            return
        }
        layers.swapAt(index, index + offset)
    }

    private func remove(_ id: UUID) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        layers.remove(at: index)
        if selectedID == id { select(layers.isEmpty ? nil : layers[min(index, layers.count - 1)].id) }
    }

    private func update(_ id: UUID, transform: (inout StyleLayerDecision) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
        transform(&layers[index])
    }

    private func binding<Value>(_ layer: StyleLayerDecision, _ path: WritableKeyPath<StyleLayerDecision, Value>)
    -> Binding<Value> {
        Binding {
            layers.first(where: { $0.id == layer.id })?[keyPath: path] ?? layer[keyPath: path]
        } set: { value in
            update(layer.id) { $0[keyPath: path] = value }
        }
    }

    private func texture(_ layer: StyleLayerDecision, _ path: WritableKeyPath<StyleTexture, Double>) -> Binding<Double> {
        Binding {
            (layers.first(where: { $0.id == layer.id })?.texture ?? StyleTexture())[keyPath: path]
        } set: { value in
            update(layer.id) {
                var settings = $0.texture ?? StyleTexture()
                settings[keyPath: path] = value
                $0.texture = settings == StyleTexture() ? nil : settings
            }
        }
    }

    private func maskBinding(_ layer: StyleLayerDecision) -> Binding<StyleMaskMode> {
        Binding {
            layers.first(where: { $0.id == layer.id })?.mask ?? layer.mask
        } set: { new in
            if new != layer.mask { brush.erases = false }
            brush.enabled = new.usesBrush && layer.enabled && layer.hasActiveContent
            update(layer.id) { $0.mask = new }
        }
    }

    private func styleBinding(_ layer: StyleLayerDecision) -> Binding<String?> {
        Binding {
            layers.first(where: { $0.id == layer.id })?.styleKey
        } set: { new in
            if new == nil { brush.enabled = false }
            update(layer.id) { $0.styleKey = new }
        }
    }
}
