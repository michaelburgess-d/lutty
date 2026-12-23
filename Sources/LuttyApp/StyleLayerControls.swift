import AppKit
import CoreGraphics
import LuttyCore
import SwiftUI

struct StyleBrushSettings: Equatable {
    /// Live Size slider range in unified diameter / shorter-side units (`0.5%`–`50%`), matching Retouch's upper bound
    /// and covering the full `StyleBrushDefaults.sizeRange` (`0.5%`–`20%`) configured in Settings.
    static let diameterRange: ClosedRange<Double> = StyleBrushDefaults.sizeRange.lowerBound...0.50

    var enabled = false
    /// Stored brush radius as a fraction of the picture's shorter side (`diameter / 2`), preserved for
    /// backwards compatibility with `StyleBrushStroke.radius` recipes and CLI commands.
    var radius = StyleBrushDefaults.factory.size / 2
    var hardness = StyleBrushDefaults.factory.hardness
    var feather = StyleBrushDefaults.factory.feather
    var erases = false
    /// Plan 15 Stage 2: session-only Sticky Object mode (strokes prompt single-object segmentation instead of painting).
    var stickyObject = false

    /// Unified brush Size unit (`diameter / shorter side`), matching Retouch brushes and `Settings › Editing › Brushes`.
    var diameter: Double {
        get { radius * 2 }
        set {
            let clamped = newValue.isFinite
                ? min(Self.diameterRange.upperBound, max(Self.diameterRange.lowerBound, newValue))
                : StyleBrushDefaults.factory.size
            radius = clamped / 2
        }
    }

    init(
        enabled: Bool = false,
        radius: Double = StyleBrushDefaults.factory.size / 2,
        hardness: Double = StyleBrushDefaults.factory.hardness,
        feather: Double = StyleBrushDefaults.factory.feather,
        erases: Bool = false,
        stickyObject: Bool = false
    ) {
        self.enabled = enabled
        self.radius = radius
        self.hardness = hardness
        self.feather = feather
        self.erases = erases
        self.stickyObject = stickyObject
    }

    init(defaults: StyleBrushDefaults, enabled: Bool = false, erases: Bool = false, stickyObject: Bool = false) {
        self.enabled = enabled
        self.radius = defaults.size / 2
        self.hardness = defaults.hardness
        self.feather = defaults.feather
        self.erases = erases
        self.stickyObject = stickyObject
    }

    mutating func apply(_ defaults: StyleBrushDefaults) {
        radius = defaults.size / 2
        hardness = defaults.hardness
        feather = defaults.feather
    }

    mutating func rebase(from old: StyleBrushDefaults, to new: StyleBrushDefaults) {
        radius = StyleBrushDefaults.rebase(radius, from: old.size / 2, to: new.size / 2)
        hardness = StyleBrushDefaults.rebase(hardness, from: old.hardness, to: new.hardness)
        feather = StyleBrushDefaults.rebase(feather, from: old.feather, to: new.feather)
    }
}

struct StyleLayerChoice: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Compact stack list rendered inside `StylesPanel`'s `Style Layers` section (Plan 34, `UX-047`, `UX-057`, `UX-058`).
struct StyleLayerControls<RowMenu: View>: View {
    @Binding var layers: [StyleLayerDecision]
    @Binding var selectedID: UUID?
    @Binding var brush: StyleBrushSettings
    /// Optional smart-mask context for `32×18` matte thumbnails, coverage read-outs, and click-to-show-overlay (`UX-057`).
    var smartMasks: SmartMaskRowContext? = nil
    /// The context and overflow menu for a layer's row: the same adjustments its library tile offers.
    var rowMenu: ((StyleLayerDecision) -> RowMenu)?
    var onRowFocusChanged: (Bool) -> Void = { _ in }
    /// Optional native AppKit context menu builder for a layer row (e.g. supplying `onSaveCustomStyle`).
    /// Falls back to `StyleLayerMenu.nsMenu(workspace:layer:)` when `rowMenu` is present.
    var rowNativeMenu: (@MainActor (StyleLayerDecision) -> NSMenu?)? = nil
    /// Direct undoable delete handler for the row's visible trash button; falls back to removing from `layers`.
    var onDeleteLayer: ((StyleLayerDecision) -> Void)? = nil
    @EnvironmentObject private var workspace: Workspace
    @FocusState private var focusedRowID: UUID?

    init(
        layers: Binding<[StyleLayerDecision]>,
        selectedID: Binding<UUID?>,
        brush: Binding<StyleBrushSettings>,
        smartMasks: SmartMaskRowContext? = nil,
        rowMenu: ((StyleLayerDecision) -> RowMenu)?,
        onRowFocusChanged: @escaping (Bool) -> Void = { _ in },
        rowNativeMenu: (@MainActor (StyleLayerDecision) -> NSMenu?)? = nil,
        onDeleteLayer: ((StyleLayerDecision) -> Void)? = nil
    ) {
        _layers = layers
        _selectedID = selectedID
        _brush = brush
        self.smartMasks = smartMasks
        self.rowMenu = rowMenu
        self.onRowFocusChanged = onRowFocusChanged
        self.rowNativeMenu = rowNativeMenu
        self.onDeleteLayer = onDeleteLayer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if layers.isEmpty {
                LuttyEmptyState(
                    "No layers yet. Double-click a style, or use Add to brush a change onto part of the picture.",
                    systemImage: nil
                )
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(layers.reversed().enumerated()), id: \.element.id) { offset, layer in
                        row(layer, orderNumber: offset + 1)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Style layers, top first")
                .accessibilityIdentifier("lutty.styleLayers.rows")
            }
        }
        .onChange(of: focusedRowID) { _, id in onRowFocusChanged(id != nil) }
        .onDisappear { onRowFocusChanged(false) }
        .luttyOwnsKeys([.space, .returnKey, .delete], focused: focusedRowID != nil)
    }

    /// One layer: selection bar, eye toggle, kind glyph, name + single crisp secondary fact,
    /// `32×18` matte thumbnail (`UX-057`), strength/hidden, and `⋯` actions menu (`Plan 100 A2-21`).
    private func row(_ layer: StyleLayerDecision, orderNumber: Int) -> some View {
        let selected = layer.id == selectedID
        let summary = StyleStackEditing.summary(layer)
        let secondaryCaption = rowSecondarySummary(for: layer)
        let accessibilityValue = [summary, secondaryCaption, StyleStackEditing.position(of: layer.id, in: layers)]
            .compactMap { $0 }
            .joined(separator: ", ")
        let isDuplicateTarget = selected || (selectedID == nil && layer.id == layers.last?.id)
        let contextMenuEnabled = rowNativeMenu != nil || rowMenu != nil
        let nativeMenuAction = rowNativeMenu
        let ws = workspace

        return StyleLayerRow(
            layer: layer,
            orderNumber: orderNumber,
            selected: selected,
            summary: summary,
            secondaryCaption: secondaryCaption,
            accessibilityValue: accessibilityValue,
            contextMenuEnabled: contextMenuEnabled,
            isDuplicateTarget: isDuplicateTarget,
            smartMatte: layer.mask != .whole ? smartMasks?.matteThumbnail(layer.id) : nil,
            focusedRowID: $focusedRowID,
            onToggle: { toggle(layer.id) },
            onSelect: { select(layer.id) },
            onDelete: {
                if let onDeleteLayer {
                    onDeleteLayer(layer)
                } else {
                    remove(layer.id)
                }
            },
            onMaskTap: {
                if let smartMasks {
                    smartMasks.showMaskThumbnailOverlay(layer.id)
                } else {
                    select(layer.id)
                }
            },
            makeContextMenu: {
                if let nativeMenuAction {
                    return nativeMenuAction(layer)
                }
                return StyleLayerMenu.nsMenu(workspace: ws, layer: layer)
            },
            rowMenu: rowMenu
        )
    }

    /// Single crisp secondary fact per row (`Plan 100 A2-21`): mask state prioritised over adjustment summary.
    private func rowSecondarySummary(for layer: StyleLayerDecision) -> String? {
        if layer.mask.usesBrush {
            if layer.mask == .inverseBrush && layer.strokes.isEmpty {
                return "Brush · filled"
            } else if layer.strokes.isEmpty {
                return "Brush · not painted yet"
            } else {
                let count = layer.strokes.count
                return "Brush · \(count == 1 ? "1 stroke" : "\(count) strokes")"
            }
        } else if layer.mask == .smart, let config = layer.smartMask {
            if smartMasks?.isCrowdFallback(layer.id) == true {
                return "Person · all (crowd)"
            } else if let coverage = smartMasks?.coverageFraction(layer.id) {
                return "\(config.kind.title) · \(Int((coverage * 100).rounded()))% of frame"
            } else {
                return config.kind.title
            }
        }
        if let adjustments = layer.adjustments {
            let items = AdjustmentSummaryFormatter.summaryItems(for: adjustments, includeVignette: false)
            if items.isEmpty {
                return "No adjustments yet"
            }
            return items.prefix(2).joined(separator: " · ")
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

extension StyleLayerControls where RowMenu == EmptyView {
    init(
        layers: Binding<[StyleLayerDecision]>,
        selectedID: Binding<UUID?>,
        brush: Binding<StyleBrushSettings>,
        smartMasks: SmartMaskRowContext? = nil,
        onRowFocusChanged: @escaping (Bool) -> Void = { _ in },
        rowNativeMenu: (@MainActor (StyleLayerDecision) -> NSMenu?)? = nil,
        onDeleteLayer: ((StyleLayerDecision) -> Void)? = nil
    ) {
        self.init(
            layers: layers,
            selectedID: selectedID,
            brush: brush,
            smartMasks: smartMasks,
            rowMenu: nil,
            onRowFocusChanged: onRowFocusChanged,
            rowNativeMenu: rowNativeMenu,
            onDeleteLayer: onDeleteLayer
        )
    }
}

/// Thin generic row wrapper composing selection bar, non-generic `StyleLayerRowLabel`, optional matte thumbnail,
/// and optional `⋯` actions menu.
private struct StyleLayerRow<RowMenu: View>: View {
    let layer: StyleLayerDecision
    let orderNumber: Int
    let selected: Bool
    let summary: String
    let secondaryCaption: String?
    let accessibilityValue: String
    let contextMenuEnabled: Bool
    let isDuplicateTarget: Bool
    let smartMatte: CGImage?
    let focusedRowID: FocusState<UUID?>.Binding
    let onToggle: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void
    let onMaskTap: () -> Void
    let makeContextMenu: @MainActor () -> NSMenu?
    let rowMenu: ((StyleLayerDecision) -> RowMenu)?

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(selected ? LuttyTheme.accent : .clear)
                .frame(width: 2.5, height: 18)
                .accessibilityHidden(true)

            StyleLayerRowLabel(
                layer: layer,
                orderNumber: orderNumber,
                selected: selected,
                summary: summary,
                secondaryCaption: secondaryCaption,
                accessibilityValue: accessibilityValue,
                contextMenuEnabled: contextMenuEnabled,
                focusedRowID: focusedRowID,
                onToggle: onToggle,
                onSelect: onSelect,
                onDelete: onDelete,
                makeContextMenu: makeContextMenu
            )

            if layer.mask != .whole {
                StyleMaskThumbnailView(
                    layer: layer,
                    smartMatte: smartMatte,
                    onTap: onMaskTap
                )
            }

            if let rowMenu {
                LuttyIconMenu(
                    title: "Layer actions for \(layer.name)",
                    systemImage: "ellipsis",
                    detail: "Adjusts, reorders or deletes \(layer.name)."
                ) {
                    rowMenu(layer)
                }
                .tutorialTarget(.duplicateInvertedMask, enabled: isDuplicateTarget)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styleLayers.row.\(layer.id.uuidString)")
    }
}

/// Non-generic row body (eye toggle + selectable name/summary/strength + interaction, context menu & accessibility)
/// extracted out of generic `StyleLayerControls<RowMenu>`.
private struct StyleLayerRowLabel: View {
    let layer: StyleLayerDecision
    let orderNumber: Int
    let selected: Bool
    let summary: String
    let secondaryCaption: String?
    let accessibilityValue: String
    let contextMenuEnabled: Bool
    let focusedRowID: FocusState<UUID?>.Binding
    let onToggle: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void
    let makeContextMenu: @MainActor () -> NSMenu?

    var body: some View {
        let eyeColor = layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary
        let eyeAccessibilityLabel = layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)"
        let eyeTooltipTitle = layer.enabled ? "Hide Layer" : "Show Layer"
        let eyeTooltipDetail = "Toggles the effect of \(layer.name). A hidden layer keeps its strength, mask and order."
        let kindSymbol = layer.isAdjustmentLayer ? "slider.horizontal.3" : "diamond"
        let kindColor = selected ? LuttyTheme.accent : LuttyTheme.secondary
        let nameColor = selected ? LuttyTheme.accent : (layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
        let strengthText = layer.enabled ? StyleStackEditing.percent(layer.strength) : "Hidden"
        let rowTooltipDetail = summary + ". Click to edit its settings, or right-click for layer actions."

        HStack(spacing: 4) {
            Button(action: onToggle) {
                Image(systemName: layer.enabled ? "eye" : "eye.slash")
                    .frame(width: 20, height: 20)
                    .foregroundStyle(eyeColor)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(eyeAccessibilityLabel)
            .optionTooltip(eyeTooltipTitle, detail: eyeTooltipDetail, action: selected ? .toggleStyle : nil)

            // The name area is not a SwiftUI Button so secondary and Control-clicks pass through to `.luttyContextMenu`.
            HStack(spacing: 5) {
                Image(systemName: kindSymbol)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(kindColor)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(layer.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(nameColor)
                        .fontWeight(selected ? .semibold : .regular)
                        .italic(!layer.enabled)
                    if let secondaryCaption {
                        Text(secondaryCaption)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                Text(strengthText)
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(LuttyTheme.secondaryFont)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.badgeCornerRadius) } }
            .contentShape(Rectangle())
            .overlay {
                StyleTilePointer(single: { _ in
                    if NSApp.keyWindow?.firstResponder is NSTextView {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    onSelect()
                    focusedRowID.wrappedValue = layer.id
                }, double: nil)
                    .accessibilityHidden(true)
            }
            .focusable()
            .focused(focusedRowID, equals: layer.id)
            .onKeyPress(keys: [.return, .space]) { press in
                guard press.phase == .down, !press.modifiers.contains(.control) else { return .ignored }
                onSelect()
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward]) { press in
                guard press.phase == .down, press.modifiers.isEmpty else { return .ignored }
                onDelete()
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Layer \(orderNumber): \(layer.name)")
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSelect() }
            .accessibilityAddTraits(selected ? .isSelected : [])
            // Outside the focus and the combined element, so ⌃Return and VoiceOver's Show Menu reach it.
            .luttyContextMenu(isEnabled: contextMenuEnabled, makeMenu: makeContextMenu)
            .optionTooltip(layer.name, detail: rowTooltipDetail)
        }
    }
}

/// Level 2 **Texture** disclosure (`id: "styles.layer.texture"`) mounted inside `Style on Mask` (`Plan 107`)
/// for Glow, Halation and Film Grain on any masked layer (including hybrid Style + Adjustments layers).
struct StyleLayerTextureDisclosure: View {
    let layer: StyleLayerDecision
    @Binding var layers: [StyleLayerDecision]
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onResetTexture: (() -> Void)? = nil

    private var textureDetail: String? {
        guard let texture = layer.texture else { return nil }
        let count = [texture.glow, texture.halation, texture.grain].filter { $0 > 0 }.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 adjusted" : "\(count) adjusted"
    }

    var body: some View {
        LuttyDisclosure(
            "Texture",
            id: "styles.layer.texture",
            detail: textureDetail,
            level: .group,
            defaultExpanded: false
        ) {
            textureSlider("Glow", path: \.glow)
            textureSlider("Halation", path: \.halation)
            textureSlider("Film Grain", path: \.grain)
        }
        .resetAction(
            title: "Reset Mask Texture",
            detail: "Resets glow, halation and film grain on this mask to 0%. ⌘Z restores them.",
            target: "0%",
            disabled: layer.texture == nil
        ) {
            if let onResetTexture {
                onResetTexture()
            } else {
                update { $0.texture = nil }
            }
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

    private func update(_ transform: (inout StyleLayerDecision) -> Void) {
        guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
        transform(&layers[index])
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
}
