import Foundation

/// Migrated tonal and detail brush presets that author non-destructive Local Mask layers
/// (`StyleLayerDecision`) with curated `PictureAdjustments` and default brush geometry.
///
/// Legacy `RetouchToolKind` strokes (`.dodge`, `.burn`, `.sponge`, `.clarity`, `.sharpen`, `.blur`)
/// remain 100% supported for backward compatibility with existing saved files, recipes, and CLI commands.
public enum LocalMaskBrushPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case dodge
    case burn
    case spongeSaturate
    case spongeDesaturate
    case clarity
    case sharpen
    case soften

    public var id: String { rawValue }

    /// Short display title shown in the brush preset strip and default layer name.
    public var title: String {
        switch self {
        case .dodge: "Dodge"
        case .burn: "Burn"
        case .spongeSaturate: "Sponge +"
        case .spongeDesaturate: "Sponge −"
        case .clarity: "Clarity"
        case .sharpen: "Sharpen"
        case .soften: "Soften"
        }
    }

    /// Spoken accessibility label expanding symbolic titles (`+` / `−`).
    public var accessibilityTitle: String {
        switch self {
        case .dodge: "Dodge"
        case .burn: "Burn"
        case .spongeSaturate: "Sponge Saturate"
        case .spongeDesaturate: "Sponge Desaturate"
        case .clarity: "Clarity"
        case .sharpen: "Sharpen"
        case .soften: "Soften"
        }
    }

    /// Concise en-GB description for tooltips and accessibility hints.
    public var detail: String {
        switch self {
        case .dodge: "Lifts local exposure and shadows."
        case .burn: "Deepens local exposure and highlights."
        case .spongeSaturate: "Boosts local colour saturation and vibrance."
        case .spongeDesaturate: "Reduces local colour saturation."
        case .clarity: "Enhances local micro-contrast and midtone structure."
        case .sharpen: "Crisps local edge detail."
        case .soften: "Gently softens local texture and contrast."
        }
    }

    /// SF Symbol name representing this brush preset.
    public var systemImage: String {
        switch self {
        case .dodge: "sun.max"
        case .burn: "moon"
        case .spongeSaturate: "drop.fill"
        case .spongeDesaturate: "drop"
        case .clarity: "circle.lefthalf.filled"
        case .sharpen: "triangle"
        case .soften: "aqi.medium"
        }
    }

    /// Curated local `PictureAdjustments` guaranteed to be vignette-free, depth-free, and within valid bounds.
    public var adjustments: PictureAdjustments {
        var values = PictureAdjustments()
        switch self {
        case .dodge:
            values.exposure = 0.65
            values.shadows = 0.20
        case .burn:
            values.exposure = -0.65
            values.highlights = -0.20
        case .spongeSaturate:
            values.saturation = 0.35
            values.vibrance = 0.20
        case .spongeDesaturate:
            values.saturation = -0.45
        case .clarity:
            values.definition = 0.45
            values.contrast = 0.10
        case .sharpen:
            values.sharpness = 0.55
            values.definition = 0.15
        case .soften:
            // `PictureAdjustments.definition` is bounded to 0...1, so local softening pairs
            // spatial noise reduction with a gentle local contrast reduction.
            values.noiseReduction = 0.50
            values.contrast = -0.15
        }
        return values.withoutVignette
    }

    /// Default normalised brush radius (fraction of short edge).
    public var defaultBrushSize: Double {
        switch self {
        case .dodge, .burn, .spongeSaturate, .spongeDesaturate, .soften: 0.06
        case .clarity: 0.05
        case .sharpen: 0.04
        }
    }

    /// Default brush feather (`0...1`).
    public var defaultBrushFeather: Double {
        switch self {
        case .dodge, .burn: 0.55
        case .spongeSaturate, .spongeDesaturate: 0.50
        case .clarity: 0.40
        case .sharpen: 0.35
        case .soften: 0.60
        }
    }

    /// Default brush hardness (`0...1`).
    public var defaultBrushHardness: Double {
        switch self {
        case .dodge, .burn: 0.30
        case .spongeSaturate, .spongeDesaturate: 0.35
        case .clarity: 0.50
        case .sharpen: 0.60
        case .soften: 0.25
        }
    }

    /// Builds a ready-to-paint `StyleLayerDecision` using a deduplicated name against `existingLayers`.
    public func makeLayer(
        id: UUID = UUID(),
        existingLayers: [StyleLayerDecision] = [],
        mask: StyleMaskMode = .brush,
        strength: Double = 1.0
    ) -> StyleLayerDecision {
        let name = StyleStackEditing.uniqueLayerName(base: "\(title) Mask", in: existingLayers)
        return StyleLayerDecision.adjustmentBrush(
            id: id,
            name: name,
            adjustments: adjustments.withoutVignette,
            mask: mask,
            strength: strength
        )
    }
}
