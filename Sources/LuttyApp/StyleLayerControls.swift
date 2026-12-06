import AppKit
import LuttyCore
import SwiftUI

struct StyleBrushSettings: Equatable {
    var enabled = false
    var radius = StyleBrushDefaults.factory.size
    var hardness = StyleBrushDefaults.factory.hardness
    var feather = StyleBrushDefaults.factory.feather
    var erases = false

    init(
        enabled: Bool = false,
        radius: Double = StyleBrushDefaults.factory.size,
        hardness: Double = StyleBrushDefaults.factory.hardness,
        feather: Double = StyleBrushDefaults.factory.feather,
        erases: Bool = false
    ) {
        self.enabled = enabled
        self.radius = radius
        self.hardness = hardness
        self.feather = feather
        self.erases = erases
    }

    init(defaults: StyleBrushDefaults, enabled: Bool = false, erases: Bool = false) {
        self.enabled = enabled
        self.radius = defaults.size
        self.hardness = defaults.hardness
        self.feather = defaults.feather
        self.erases = erases
    }

    mutating func apply(_ defaults: StyleBrushDefaults) {
        radius = defaults.size
        hardness = defaults.hardness
        feather = defaults.feather
    }

    mutating func rebase(from old: StyleBrushDefaults, to new: StyleBrushDefaults) {
        radius = StyleBrushDefaults.rebase(radius, from: old.size, to: new.size)
        hardness = StyleBrushDefaults.rebase(hardness, from: old.hardness, to: new.hardness)
        feather = StyleBrushDefaults.rebase(feather, from: old.feather, to: new.feather)
    }
}

struct StyleLayerChoice: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Compact stack list rendered inside `StylesPanel`'s `Style Layers` section (Plan 34).
struct StyleLayerControls: View {
    @Binding var layers: [StyleLayerDecision]
    @Binding var selectedID: UUID?
    @Binding var brush: StyleBrushSettings
    /// The context and overflow menu for a layer's row: the same adjustments its library tile offers.
    var rowMenu: ((StyleLayerDecision) -> AnyView)?
    var onRowFocusChanged: (Bool) -> Void = { _ in }
    @FocusState private var focusedRowID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if layers.isEmpty {
                Text("Click a style to use it. Add a layer to change part of the picture.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(layers.reversed()) { layer in row(layer) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Style layers, top first")
                .accessibilityIdentifier("lutty.styleLayers.rows")
            }
        }
        .onChange(of: focusedRowID) { _, id in onRowFocusChanged(id != nil) }
        .onDisappear { onRowFocusChanged(false) }
    }

    /// One layer: selection bar, eye toggle, kind glyph, name, mask glyph, strength/hidden, and `⋯` actions menu.
    /// Right-click or Control-click on the name opens the same `StyleLayerMenu`.
    private func row(_ layer: StyleLayerDecision) -> some View {
        let selected = layer.id == selectedID
        let summary = StyleStackEditing.summary(layer)
        return HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(selected ? LuttyTheme.accent : .clear)
                .frame(width: 2.5, height: 16)
                .accessibilityHidden(true)

            Button { toggle(layer.id) } label: {
                Image(systemName: layer.enabled ? "eye" : "eye.slash")
                    .frame(width: 20, height: 20)
                    .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
            .optionTooltip(layer.enabled ? "Hide Layer" : "Show Layer",
                           detail: "Toggle the effect of \(layer.name). A hidden layer keeps its strength, mask and place.")

            // The name area is not a SwiftUI Button. A plain Button under the pointer kept a secondary click from
            // reaching a menu on the row around it, so this area takes its primary click through the same AppKit
            // surface as a style tile, which passes secondary and Control-clicks on to the menu attached here.
            // Keyboard focus, Return/Space/Delete, and the VoiceOver button and actions are kept.
            HStack(spacing: 5) {
                Image(systemName: layer.isAdjustmentLayer ? "slider.horizontal.3" : "diamond")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(layer.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .foregroundStyle(selected ? LuttyTheme.accent : layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .fontWeight(selected ? .semibold : .regular)
                    .italic(!layer.enabled)
                Spacer(minLength: 4)
                if let maskGlyph = maskIcon(for: layer) {
                    Image(systemName: maskGlyph.symbol)
                        .font(.system(size: 11))
                        .foregroundStyle(maskGlyph.active && layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                Text(layer.enabled ? StyleStackEditing.percent(layer.strength) : "Hidden")
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(LuttyTheme.secondaryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: 5) } }
            .contentShape(Rectangle())
            .overlay {
                StyleTilePointer(single: { _ in
                    if NSApp.keyWindow?.firstResponder is NSTextView {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    select(layer.id)
                    focusedRowID = layer.id
                }, double: nil)
                    .accessibilityHidden(true)
            }
            .contextMenu {
                if let rowMenu { rowMenu(layer) }
            }
            .focusable()
            .focused($focusedRowID, equals: layer.id)
            .onKeyPress(keys: [.return, .space]) { press in
                guard press.phase == .down else { return .ignored }
                select(layer.id)
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward]) { press in
                guard press.phase == .down, press.modifiers.isEmpty else { return .ignored }
                remove(layer.id)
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

            if let rowMenu {
                Menu {
                    rowMenu(layer)
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(LuttyTheme.primary)
                        .frame(width: LuttyTheme.actionMinSize, height: LuttyTheme.actionMinSize)
                        .background { LuttyTheme.optionSurface(selected: false) }
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Layer actions for \(layer.name)")
                .optionTooltip("Layer Actions", detail: "Adjust, reorder or delete \(layer.name).")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styleLayers.row.\(layer.id.uuidString)")
    }

    private func maskIcon(for layer: StyleLayerDecision) -> (symbol: String, active: Bool)? {
        if layer.mask.usesBrush {
            let painted = layer.mask == .inverseBrush || !layer.strokes.isEmpty
            return (painted ? "paintbrush.pointed.fill" : "paintbrush.pointed", painted)
        }
        if layer.mask == .smart {
            let symbol = layer.smartMask?.kind == .depth ? "square.3.layers.3d" : "circle.dashed"
            return (symbol, true)
        }
        return nil
    }

    private func select(_ id: UUID?) {
        if selectedID != id { brush.enabled = false }
        selectedID = id
    }

    private func toggle(_ id: UUID) {
        update(id) { $0.enabled.toggle() }
        if id == selectedID, layers.first(where: { $0.id == id })?.enabled == false { brush.enabled = false }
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
}

/// Top-level Layer settings section for the selected style layer (`id: "styleLayers.settings"`, Plan 34).
struct StyleLayerSettingsSection: View {
    let layer: StyleLayerDecision
    @Binding var layers: [StyleLayerDecision]
    @Binding var brush: StyleBrushSettings
    let choices: [StyleLayerChoice]
    var onEditingChanged: (Bool) -> Void = { _ in }
    var canResetSettings: Bool = false
    var onResetSettings: (() -> Void)? = nil
    var onResetTexture: (() -> Void)? = nil

    @AppStorage(StyleLayerMenu.settingsExpandedKey) private var settingsExpanded = false

    var body: some View {
        LuttyDisclosure("Layer", id: "styleLayers.settings", systemImage: "square.stack",
                        detail: layer.name, expanded: $settingsExpanded) {
            LuttyFormRow("Name", field: true) {
                TextField("Layer name", text: binding(\.name))
            }

            if !layer.isAdjustmentLayer {
                LuttyPicker("Style", selection: styleBinding, choices: styleChoices)
            }

            LuttyInlineSliderRow(
                title: "Strength",
                value: binding(\.strength),
                range: 0...1,
                resetTo: StyleLayerDecision().strength,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Layer Strength",
                onEditingChanged: onEditingChanged
            )

            if layer.styleKey != nil && !layer.isAdjustmentLayer {
                LuttyDisclosure("Texture", id: "styles.layer.texture", level: .group, defaultExpanded: false) {
                    textureSlider("Glow", path: \.glow)
                    textureSlider("Halation", path: \.halation)
                    textureSlider("Film Grain", path: \.grain)
                }
                .resetAction(title: "Reset Layer Texture",
                             detail: "Reset glow, halation and film grain on this layer.",
                             disabled: layer.texture == nil) {
                    if let onResetTexture {
                        onResetTexture()
                    } else {
                        update { $0.texture = nil }
                    }
                }
            }
        }
        .resetAction(title: "Reset Layer Settings",
                     detail: "Reset layer strength, texture and visibility to defaults.",
                     disabled: !canResetSettings || onResetSettings == nil) {
            onResetSettings?()
        }
    }

    private func textureSlider(_ title: String, path: WritableKeyPath<StyleTexture, Double>) -> some View {
        LuttyInlineSliderRow(
            title: title,
            value: texture(path),
            range: 0...1,
            resetTo: 0,
            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
            labelWidth: 65,
            readoutWidth: 44,
            onEditingChanged: onEditingChanged
        )
    }

    private var styleChoices: [LuttyChoice<String?>] {
        var options: [LuttyChoice<String?>] = [.init(nil, "None")]
        if let key = layer.styleKey, !choices.contains(where: { $0.id == key }) {
            options.append(.init(key, URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent))
        }
        return options + choices.map { .init($0.id, $0.title) }
    }

    private func update(_ transform: (inout StyleLayerDecision) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
        transform(&layers[index])
    }

    private func binding<Value>(_ path: WritableKeyPath<StyleLayerDecision, Value>) -> Binding<Value> {
        Binding {
            layers.first(where: { $0.id == layer.id })?[keyPath: path] ?? layer[keyPath: path]
        } set: { value in
            update { $0[keyPath: path] = value }
        }
    }

    private func texture(_ path: WritableKeyPath<StyleTexture, Double>) -> Binding<Double> {
        Binding {
            (layers.first(where: { $0.id == layer.id })?.texture ?? StyleTexture())[keyPath: path]
        } set: { value in
            update {
                var settings = $0.texture ?? StyleTexture()
                settings[keyPath: path] = value
                $0.texture = settings == StyleTexture() ? nil : settings
            }
        }
    }

    private var styleBinding: Binding<String?> {
        Binding {
            layers.first(where: { $0.id == layer.id })?.styleKey
        } set: { new in
            if new == nil { brush.enabled = false }
            update { $0.styleKey = new }
        }
    }
}
