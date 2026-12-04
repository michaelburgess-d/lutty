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
    /// - While a brush layer is being painted (`brushTarget`), the style is auditioned inside that layer's mask.
    /// - The Original tile (`key == nil`) previews the stack without styles, or, while painting, the stack
    ///   without the painted layer.
    public static func audition(key: String?, name: String, previewID: UUID, brushTarget: UUID? = nil,
                                in layers: [StyleLayerDecision]) -> [StyleLayerDecision] {
        var result = layers
        if let brushTarget, let index = result.firstIndex(where: { $0.id == brushTarget && $0.mask.usesBrush }) {
            if let key {
                result[index].styleKey = key
                result[index].enabled = true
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

    /// Gives one layer a different style. Its mask, strokes, strength and texture stay. A layer still carrying a
    /// generated name takes the new style's name. Returns false when the layer does not exist.
    @discardableResult
    public static func assign(key: String, name: String, toLayer id: UUID,
                              in layers: inout [StyleLayerDecision]) -> Bool {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return false }
        var layer = layers[index]
        layer.styleKey = key
        layer.enabled = true
        if isGeneratedName(layer.name) {
            layer.name = layer.mask.usesBrush ? brushLayerName(name, inverse: layer.mask == .inverseBrush) : name
        }
        layers[index] = layer
        return true
    }

    public static func brushLayerName(_ name: String, inverse: Bool) -> String {
        name + (inverse ? " Brush Out" : " Brush")
    }

    private static func isGeneratedName(_ name: String) -> Bool {
        name == StyleLayerDecision().name || name.hasSuffix(" Brush") || name.hasSuffix(" Brush Out") ||
            (name.hasPrefix("Layer ") && Int(name.dropFirst(6)) != nil)
    }
}
