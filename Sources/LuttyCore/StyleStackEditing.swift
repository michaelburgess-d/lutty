import Foundation

/// Edits to the style stack that must leave the other layers alone: hover auditions, brushing a style in, and
/// giving a brush layer a different style. Every function keeps the order, strength, visibility and mask of the
/// layers it does not target.
public enum StyleStackEditing {
    /// The stack to show while a library tile is hovered. Nothing is committed.
    ///
    /// - The committed stack stays visible, including brushed layers.
    /// - A style the stack already holds as a whole-frame layer is shown through that layer (enabled if it was
    ///   hidden) rather than added a second time.
    /// - Any other style is shown as a whole-frame layer on top of the stack.
    /// - While a layer is being painted or refined with the brush (`brushTarget`) — a brush layer, adjustment
    ///   brush layer, or smart-mask layer — the style is auditioned inside that layer's mask, preserving any
    ///   existing local adjustments (hybrid preview).
    /// - The Original tile (`key == nil`) previews the stack without styles, or, while painting a local mask,
    ///   previews the mask without its creative style (keeping local adjustments if present, or hiding a pure
    ///   style mask layer).
    public static func audition(key: String?, name: String, previewID: UUID, brushTarget: UUID? = nil,
                                in layers: [StyleLayerDecision]) -> [StyleLayerDecision] {
        var result = layers
        if let brushTarget, let index = result.firstIndex(where: { $0.id == brushTarget }) {
            if let key {
                result[index].styleKey = key
                result[index].enabled = true
            } else if result[index].isAdjustmentLayer {
                result[index].styleKey = nil
                result[index].texture = nil
            } else {
                result[index].enabled = false
            }
            return result
        }
        guard let key else { return [] }
        if let index = result.firstIndex(where: { $0.styleKey == key && $0.mask == .whole }) {
            result[index].enabled = true
            return result
        }
        result.append(StyleLayerDecision(id: previewID, name: name, styleKey: key))
        return result
    }

    /// Whole-frame base look layers (`mask == .whole`), in bottom-to-top render order.
    public static func baseLookLayers(in layers: [StyleLayerDecision]) -> [StyleLayerDecision] {
        layers.filter { $0.mask == .whole }
    }

    /// Local masked layers (`mask != .whole`), in bottom-to-top render order.
    public static func localMaskLayers(in layers: [StyleLayerDecision]) -> [StyleLayerDecision] {
        layers.filter { $0.mask != .whole }
    }

    /// Explicitly stacks (or re-enables if already present whole-frame) a whole-frame LUT in the
    /// base-look band below Local Masks. Returns the layer's identifier.
    @discardableResult
    public static func stackBaseLook(
        key: String,
        name: String,
        strength: Double = 1.0,
        in layers: inout [StyleLayerDecision]
    ) -> UUID {
        let clampedStrength = PictureAdjustments.clamp(strength, to: 0...1)
        if let existing = layers.firstIndex(where: { $0.styleKey == key && $0.mask == .whole }) {
            layers[existing].enabled = true
            layers[existing].strength = clampedStrength
            return layers[existing].id
        }
        let added = StyleLayerDecision(name: name, styleKey: key, strength: clampedStrength)
        if let firstLocalMask = layers.firstIndex(where: { $0.mask != .whole }) {
            layers.insert(added, at: firstLocalMask)
        } else {
            layers.append(added)
        }
        return added.id
    }

    /// Adds a brush layer for the style on top of the stack and returns its identifier. The mask starts empty:
    /// a Brush layer shows nothing until painted, and an Inverse Brush layer covers the frame until painted out.
    @discardableResult
    public static func brushIn(key: String, name: String, inverse: Bool = false,
                               to layers: inout [StyleLayerDecision]) -> UUID {
        let layer = StyleLayerDecision(name: brushLayerName(name, inverse: inverse), styleKey: key,
                                       mask: inverse ? .inverseBrush : .brush)
        layers.append(layer)
        return layer.id
    }

    /// Adds an adjustment brush layer on top of the stack and returns its identifier.
    @discardableResult
    public static func newAdjustmentBrush(
        name: String = "Adjustment Brush",
        mask: StyleMaskMode = .brush,
        adjustments: PictureAdjustments = PictureAdjustments(),
        to layers: inout [StyleLayerDecision]
    ) -> UUID {
        let layer = StyleLayerDecision.adjustmentBrush(name: name, adjustments: adjustments, mask: mask)
        layers.append(layer)
        return layer.id
    }

    /// Gives one layer a creative style, turning an adjustment layer into a hybrid layer if it also carries
    /// adjustments. Its mask, strokes, strength, adjustments, and texture stay. A non-adjustment layer still
    /// carrying a generated name takes the new style's name. Returns false when the layer does not exist.
    @discardableResult
    public static func assign(key: String, name: String, toLayer id: UUID,
                              in layers: inout [StyleLayerDecision]) -> Bool {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return false }
        var layer = layers[index]
        layer.styleKey = key
        layer.enabled = true
        if isGeneratedName(layer.name) && !layer.isAdjustmentLayer {
            layer.name = layer.mask.usesBrush ? brushLayerName(name, inverse: layer.mask == .inverseBrush) : name
        }
        layers[index] = layer
        return true
    }

    /// Clears `styleKey` and `texture` on a layer while preserving its mask, strokes, `smartMask`,
    /// `brushTrack`, and `adjustments`. Returns false when the layer does not exist.
    @discardableResult
    public static func clearStyle(onLayer id: UUID, in layers: inout [StyleLayerDecision]) -> Bool {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return false }
        layers[index].styleKey = nil
        layers[index].texture = nil
        return true
    }

    /// The whole-frame layers a saved custom style put on the stack, in the order of `template` (the layers applying
    /// it would add). Strength and visibility may have changed since. Empty unless every layer is still there.
    public static func applied(_ template: [StyleLayerDecision],
                               in layers: [StyleLayerDecision]) -> [StyleLayerDecision] {
        var remaining = layers.filter { $0.mask == .whole }
        var found: [StyleLayerDecision] = []
        for wanted in template {
            guard let index = remaining.firstIndex(where: {
                $0.name == wanted.name && $0.styleKey == wanted.styleKey && $0.texture == wanted.texture
                    && $0.adjustments == wanted.adjustments
            }) else { return [] }
            found.append(remaining.remove(at: index))
        }
        return found
    }

    public static func brushLayerName(_ name: String, inverse: Bool) -> String {
        name + (inverse ? " Brush Out" : " Brush")
    }

    private static func isGeneratedName(_ name: String) -> Bool {
        name == StyleLayerDecision().name || name.hasSuffix(" Brush") || name.hasSuffix(" Brush Out") ||
            (name.hasPrefix("Layer ") && Int(name.dropFirst(6)) != nil)
    }
}

/// How the style stack uses one library style, so its tile can say so: a whole-frame layer that is shown or hidden,
/// and any brush layers painted with the style. A library tile acts on the whole-frame layer; brush layers are
/// listed separately in its menu.
public struct StyleTileMembership: Equatable, Sendable {
    public enum Whole: Equatable, Sendable {
        case absent
        case shown(strength: Double)
        case hidden
    }

    public enum Brush: Equatable, Sendable {
        case absent
        /// At least one shown brush layer changes the picture: it has strokes, or it is an Inverse Brush layer.
        case painted
        /// Shown brush layers exist, but every one is a Brush layer with no strokes yet, so nothing shows.
        case unpainted
        /// Every brush layer with this style is hidden.
        case hidden
    }

    public var whole: Whole
    public var brush: Brush
    public var brushLayers: Int

    /// `whole` overrides the stack's whole-frame layer, for a legacy single style that is not yet a layer.
    public init(key: String, layers: [StyleLayerDecision], whole: StyleLayerDecision? = nil) {
        let wholeLayer = whole ?? layers.first { $0.styleKey == key && $0.mask == .whole }
        if let wholeLayer {
            self.whole = wholeLayer.enabled ? .shown(strength: wholeLayer.strength) : .hidden
        } else {
            self.whole = .absent
        }
        let brushes = layers.filter { $0.styleKey == key && $0.mask.usesBrush }
        brushLayers = brushes.count
        let shown = brushes.filter(\.enabled)
        if brushes.isEmpty {
            brush = .absent
        } else if shown.isEmpty {
            brush = .hidden
        } else if shown.contains(where: { $0.mask == .inverseBrush || !$0.strokes.isEmpty }) {
            brush = .painted
        } else {
            brush = .unpainted
        }
    }

    public var isEmpty: Bool { whole == .absent && brush == .absent }

    /// The tile's VoiceOver value, such as "On, 75%", "Hidden" or "Off, brushed in and painted".
    public var spokenValue: String {
        var parts: [String]
        switch whole {
        case .absent: parts = brush == .absent ? [] : ["Off"]
        case .shown(let strength): parts = ["On, " + StyleStackEditing.percent(strength)]
        case .hidden: parts = ["Hidden"]
        }
        let layers = brushLayers == 1 ? "brush layer" : "\(brushLayers) brush layers"
        switch brush {
        case .absent: break
        case .painted: parts.append("brushed in and painted")
        case .unpainted: parts.append("\(layers) not painted yet")
        case .hidden: parts.append("\(layers) hidden")
        }
        return parts.joined(separator: ", ")
    }
}

extension StyleStackEditing {
    /// A strength as a whole percentage, such as "75%".
    public static func percent(_ value: Double) -> String {
        "\(Int((max(0, min(1, value)) * 100).rounded()))%"
    }

    /// What a layer's row and menus say about it besides its name: strength or "Hidden", then the mask and whether
    /// it has been painted. For example "75%", "Hidden" or "100%, Brush, 2 strokes".
    public static func summary(_ layer: StyleLayerDecision) -> String {
        var parts = [layer.enabled ? percent(layer.strength) : "Hidden"]
        if layer.isHybrid {
            parts.append("Style + Adjustments")
        } else if layer.isAdjustmentLayer {
            parts.append("Adjustment")
            if !layer.hasEffectiveAdjustments { parts.append("neutral") }
        } else if layer.styleKey == nil && layer.texture?.isActive != true {
            parts.append("No style")
        }
        if layer.mask.usesBrush {
            let strokes = layer.strokes.count
            parts.append(layer.mask.title)
            parts.append(strokes == 0 ? "not painted" : strokes == 1 ? "1 stroke" : "\(strokes) strokes")
        } else if layer.mask == .smart, let config = layer.smartMask {
            parts.append(config.kind.title)
            if config.refinement.invert { parts.append("inverted") }
        }
        return parts.joined(separator: ", ")
    }

    /// The heading of a layer's menu, naming the layer the menu acts on: "Cool · 75%".
    public static func heading(_ layer: StyleLayerDecision) -> String {
        layer.name + " · " + summary(layer)
    }

    /// The position a layer's row announces. Rows list the top layer first, and the top layer applies last.
    public static func position(of id: UUID, in layers: [StyleLayerDecision]) -> String? {
        guard let fromTop = topFirstNumber(of: id, in: layers) else { return nil }
        return "Layer \(fromTop) of \(layers.count) from the top"
    }

    /// 1-based top-first layer index (`1` = topmost layer in `Style Layers` and timeline lane-head badges, `UX-058`).
    public static func topFirstNumber(of id: UUID, in layers: [StyleLayerDecision]) -> Int? {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return nil }
        return layers.count - index
    }

    /// Content-based creation name for an adjustment brush (`UX-058`): names the layer after its largest
    /// normalized adjustment (e.g. `"Exposure Brush"`, `"Contrast Brush"`, `"Colour Balance Brush"`), falling back to
    /// `"Adjustment Brush"` when neutral. Never rewrites names on existing or saved layers.
    public static func contentBasedBrushName(
        for adjustments: PictureAdjustments,
        controls: Set<AdjustmentBrushTransfer.Control>? = nil
    ) -> String {
        let allowed: (AdjustmentBrushTransfer.Control) -> Bool = { control in
            guard control != .vignette else { return false }
            return controls?.contains(control) ?? true
        }
        let candidates: [(control: AdjustmentBrushTransfer.Control, magnitude: Double)] = [
            (.exposure, abs(adjustments.exposure) / 4.0),
            (.brilliance, abs(adjustments.brilliance)),
            (.contrast, abs(adjustments.contrast)),
            (.highlights, abs(adjustments.highlights)),
            (.shadows, abs(adjustments.shadows)),
            (.blackPoint, abs(adjustments.blackPoint)),
            (.saturation, abs(adjustments.saturation)),
            (.vibrance, abs(adjustments.vibrance)),
            (.warmth, abs(adjustments.warmth)),
            (.tint, abs(adjustments.tint)),
            (.rgb, maxRGBMagnitude(adjustments.rgb)),
            (.selectiveColour, adjustments.colours.map { max(abs($0.hue), max(abs($0.saturation), abs($0.brightness))) }.max() ?? (adjustments.colours.isEmpty ? 0 : 0.1)),
            (.brightnessCurve, adjustments.hasBrightnessCurve ? (adjustments.effectiveCurve.points.map { abs($0.y - $0.x) }.max() ?? 0.1) : 0),
            (.definition, abs(adjustments.definition)),
            (.noiseReduction, abs(adjustments.noiseReduction)),
            (.sharpness, abs(adjustments.sharpness)),
        ]
        var bestControl: AdjustmentBrushTransfer.Control?
        var bestMagnitude = 0.0
        for candidate in candidates where allowed(candidate.control) && candidate.magnitude > bestMagnitude {
            bestControl = candidate.control
            bestMagnitude = candidate.magnitude
        }
        guard let bestControl else { return "Adjustment Brush" }
        return "\(bestControl.title) Brush"
    }

    /// Deduplicates a newly created layer name against existing layers (`"Exposure Brush"`, `"Exposure Brush 2"`, ...).
    public static func uniqueLayerName(base: String, in layers: [StyleLayerDecision]) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let root = trimmed.isEmpty ? "Adjustment Brush" : trimmed
        let used = Set(layers.map(\.name))
        if !used.contains(root) { return root }
        var number = 2
        while used.contains("\(root) \(number)") { number += 1 }
        return "\(root) \(number)"
    }

    /// Unified in-use pill caption for a Style Library tile (`UX-058`): `"100% · Layer 2"`, `"Hidden · Layer 2"`,
    /// or `"Brush · Layer 1"`. The layer is named only when there are two or more. Returns `nil` when the style is not in `layers`.
    public static func tilePill(
        for key: String,
        layers: [StyleLayerDecision],
        whole: StyleLayerDecision? = nil
    ) -> String? {
        if let wholeLayer = whole ?? layers.first(where: { $0.styleKey == key && $0.mask == .whole }) {
            let number = layers.count > 1 ? topFirstNumber(of: wholeLayer.id, in: layers) : nil
            let suffix = number.map { " · Layer \($0)" } ?? ""
            if wholeLayer.enabled {
                return "\(percent(wholeLayer.strength))\(suffix)"
            }
            return "Hidden\(suffix)"
        }
        if let topBrush = layers.last(where: { $0.styleKey == key && $0.mask.usesBrush }) {
            let number = layers.count > 1 ? topFirstNumber(of: topBrush.id, in: layers) : nil
            let suffix = number.map { " · Layer \($0)" } ?? ""
            return topBrush.enabled ? "Brush\(suffix)" : "Brush hidden\(suffix)"
        }
        return nil
    }

    private static func maxRGBMagnitude(_ rgb: TonalRGBAdjustments) -> Double {
        var peak = 0.0
        for range in TonalRGBRange.allCases {
            for channel in TonalRGBChannel.allCases {
                peak = max(peak, abs(rgb[range, channel]))
            }
        }
        return peak
    }
}
