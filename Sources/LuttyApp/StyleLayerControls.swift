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
    /// The context menu for a layer's row: the same adjustments its library tile offers.
    var rowMenu: ((StyleLayerDecision) -> AnyView)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Layers").font(LuttyTheme.sectionFont)
                Spacer()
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
                Text("Click a style in the library to use it, double-click to stack it, or right-click for more.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !layers.isEmpty {
                ForEach(layers.reversed()) { layer in
                    let selected = layer.id == selectedID
                    HStack(spacing: 5) {
                        Button { toggle(layer.id) } label: {
                            Image(systemName: layer.enabled ? "eye" : "eye.slash").frame(width: 18, height: 20)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
                        .optionTooltip(layer.enabled ? "Hide Layer" : "Show Layer",
                                       detail: "Toggle the effect of \(layer.name).")

                        Button { select(layer.id) } label: {
                            HStack {
                                Text(layer.name).lineLimit(1)
                                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                Spacer()
                                if layer.mask.usesBrush { Image(systemName: "paintbrush.pointed") }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .background(selected ? Color.accentColor.opacity(0.15) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])

                        LuttyIconButton(title: "Delete \(layer.name)", systemImage: "trash",
                                        detail: "Remove this layer and its mask. Undo can restore it.", role: .destructive) {
                            remove(layer.id)
                        }
                    }
                    .contextMenu {
                        if let rowMenu { rowMenu(layer) }
                    }
                }
            }

            if let selectedID, let layer = layers.first(where: { $0.id == selectedID }) {
                Divider()
                controls(for: layer)
            }
        }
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

            LuttyPicker("Style", selection: styleBinding(layer), choices: styleChoices(for: layer))

            HStack {
                Text("Strength")
                Slider(value: binding(layer, \.strength), in: 0...1, label: { Text("Layer Strength") },
                       onEditingChanged: onEditingChanged)
                    .labelsHidden()
                    .sliderReset("Layer Strength", value: binding(layer, \.strength), to: StyleLayerDecision().strength,
                                 onReset: { onEditingChanged(false) })
                Text(layer.strength, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .font(LuttyTheme.secondaryFont)

            if layer.styleKey != nil {
                DisclosureGroup("Texture") {
                    brushSlider("Glow", value: texture(layer, \.glow), range: 0...1)
                    brushSlider("Halation", value: texture(layer, \.halation), range: 0...1)
                    brushSlider("Film Grain", value: texture(layer, \.grain), range: 0...1)
                }
            }

            LuttyPicker("Mask", selection: maskBinding(layer),
                        choices: [.init(.whole, "Whole Frame"), .init(.brush, "Brush"),
                                  .init(.inverseBrush, "Inverse Brush")])

            if layer.mask.usesBrush {
                let inverse = layer.mask == .inverseBrush
                Toggle(inverse ? "Brush Out Style" : "Paint on Picture", isOn: $brush.enabled)
                    .disabled(!layer.enabled || layer.styleKey == nil)
                if brush.enabled {
                    brushSlider("Brush Size", value: $brush.radius, range: 0.005...0.2,
                                defaultValue: StyleBrushSettings().radius)
                    brushSlider("Hardness", value: $brush.hardness, range: 0...1,
                                defaultValue: StyleBrushSettings().hardness)
                    brushSlider("Feather", value: $brush.feather, range: 0...1)
                        .optionTooltip("Feather", detail: "Extend new strokes past the brush size with a soft edge.")
                    Toggle(inverse ? "Restore Style" : "Erase", isOn: $brush.erases)
                }
                HStack {
                    LuttyIconButton(title: "Undo Stroke", systemImage: "arrow.uturn.backward", shortcut: .undoStroke) {
                        update(layer.id) { _ = $0.strokes.popLast() }
                    }
                    LuttyIconButton(title: "Clear Mask", systemImage: "eraser") { update(layer.id) { $0.strokes.removeAll() } }
                }
                .disabled(layer.strokes.isEmpty)
            }
        }
    }

    private func brushSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                             defaultValue: Double = 0) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range, label: { Text(title) }, onEditingChanged: onEditingChanged).labelsHidden()
                .sliderReset(title, value: value, to: defaultValue, onReset: { onEditingChanged(false) })
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().foregroundStyle(.secondary)
        }
        .font(LuttyTheme.secondaryFont)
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
            brush.enabled = new.usesBrush && layer.enabled && layer.styleKey != nil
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
