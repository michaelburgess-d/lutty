import Foundation

public struct CustomAdjustmentStyle: Codable, Equatable, Identifiable, Sendable {
    public static let maxNameLength = 128

    public let id: UUID
    public var name: String
    public var adjustments: PictureAdjustments
    public var createdAt: Date
    public var updatedAt: Date
    /// Optional primary creative LUT key carried by hybrid or style-backed custom styles.
    public var styleKey: String?
    /// Optional bloom/halation/grain texture carried by hybrid or style-backed custom styles.
    public var texture: StyleTexture?
    /// Optional whole-frame multi-LUT base stack (`mask == .whole`, without strokes or smart masks).
    public var baseLayers: [StyleLayerDecision]?

    public var hasStyleOrTexture: Bool {
        if styleKey != nil || texture?.isActive == true { return true }
        return baseLayers?.contains(where: { $0.styleKey != nil || $0.texture?.isActive == true }) == true
    }

    public var isAdjustmentsOnly: Bool { !hasStyleOrTexture }

    public init(
        id: UUID = UUID(),
        name: String,
        adjustments: PictureAdjustments = PictureAdjustments(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        styleKey: String? = nil,
        texture: StyleTexture? = nil,
        baseLayers: [StyleLayerDecision]? = nil
    ) {
        self.id = id
        self.name = name
        self.adjustments = adjustments.withoutVignette
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.styleKey = styleKey?.isEmpty == true ? nil : styleKey
        self.texture = texture?.isActive == true ? texture : nil
        self.baseLayers = Self.sanitizedBaseLayers(baseLayers)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, adjustments, createdAt, updatedAt, styleKey, texture, baseLayers
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        adjustments = (try values.decode(PictureAdjustments.self, forKey: .adjustments)).withoutVignette
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        let decodedKey = try values.decodeIfPresent(String.self, forKey: .styleKey)
        styleKey = decodedKey?.isEmpty == true ? nil : decodedKey
        let decodedTexture = try values.decodeIfPresent(StyleTexture.self, forKey: .texture)
        texture = decodedTexture?.isActive == true ? decodedTexture : nil
        baseLayers = Self.sanitizedBaseLayers(try values.decodeIfPresent([StyleLayerDecision].self, forKey: .baseLayers))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(adjustments.withoutVignette, forKey: .adjustments)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(updatedAt, forKey: .updatedAt)
        if let styleKey, !styleKey.isEmpty {
            try values.encode(styleKey, forKey: .styleKey)
        }
        if let texture, texture.isActive {
            try values.encode(texture, forKey: .texture)
        }
        if let sanitized = Self.sanitizedBaseLayers(baseLayers) {
            try values.encode(sanitized, forKey: .baseLayers)
        }
    }

    private static func sanitizedBaseLayers(_ layers: [StyleLayerDecision]?) -> [StyleLayerDecision]? {
        guard let layers else { return nil }
        let wholeOnly: [StyleLayerDecision] = layers.compactMap { layer in
            guard layer.mask == .whole else { return nil }
            var clean = layer
            clean.mask = .whole
            clean.strokes = []
            clean.smartMask = nil
            clean.brushTrack = nil
            if let adj = clean.adjustments {
                clean.adjustments = adj.withoutVignette
            }
            if let tex = clean.texture, !tex.isActive {
                clean.texture = nil
            }
            return clean
        }
        return wholeOnly.isEmpty ? nil : wholeOnly
    }

    public static func validatedName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxNameLength else {
            throw LuttyError.message("Give the custom style a name of 1 to \(maxNameLength) characters.")
        }
        return trimmed
    }

    /// Creates an independent layer carrying a copy of this style's values and no brush strokes,
    /// so later edits or deletion of the library entry never affect existing applications.
    /// Custom styles carrying a `styleKey` and/or active `texture` produce a hybrid `StyleLayerDecision`.
    public func makeLayer(id: UUID = UUID(), mask: StyleMaskMode = .whole, strength: Double = 1) -> StyleLayerDecision {
        let clampedStrength = PictureAdjustments.clamp(strength, to: 0...1)
        let stripped = adjustments.withoutVignette
        let activeTexture = texture?.isActive == true ? texture : nil
        let activeKey = styleKey?.isEmpty == true ? nil : styleKey
        if activeKey != nil || activeTexture != nil {
            return StyleLayerDecision(
                id: id,
                name: name,
                styleKey: activeKey,
                strength: clampedStrength,
                enabled: true,
                mask: mask,
                strokes: [],
                texture: activeTexture,
                smartMask: nil,
                adjustments: stripped == PictureAdjustments() ? nil : stripped
            )
        }
        return StyleLayerDecision.adjustmentBrush(
            id: id,
            name: name,
            adjustments: stripped,
            mask: mask,
            strength: clampedStrength
        )
    }

    /// Returns whole-frame base layers for applying this custom style to the base look band (below Local Masks).
    /// Multi-LUT custom styles expand into their sanitised whole-frame layers with fresh IDs; single styles return `[makeLayer(mask: .whole, strength: strength)]`.
    public func makeBaseLayers(strength: Double = 1) -> [StyleLayerDecision] {
        let clampedStrength = PictureAdjustments.clamp(strength, to: 0...1)
        if let sanitized = Self.sanitizedBaseLayers(baseLayers) {
            return sanitized.map { layer in
                var copy = layer
                copy.id = UUID()
                copy.mask = .whole
                copy.strokes = []
                copy.smartMask = nil
                copy.brushTrack = nil
                copy.strength = PictureAdjustments.clamp(layer.strength * clampedStrength, to: 0...1)
                return copy
            }
        }
        return [makeLayer(mask: .whole, strength: clampedStrength)]
    }
}

public enum AdjustmentBrushTransfer {
    public enum Control: String, CaseIterable, Codable, Identifiable, Sendable {
        case exposure
        case brilliance
        case contrast
        case highlights
        case shadows
        case blackPoint
        case saturation
        case vibrance
        case warmth
        case tint
        case rgb
        case selectiveColour
        case brightnessCurve
        case definition
        case noiseReduction
        case sharpness
        case vignette

        public var id: Self { self }

        public var title: String {
            switch self {
            case .exposure: "Exposure"
            case .brilliance: "Brilliance"
            case .contrast: "Contrast"
            case .highlights: "Highlights"
            case .shadows: "Shadows"
            case .blackPoint: "Black Point"
            case .saturation: "Saturation"
            case .vibrance: "Vibrance"
            case .warmth: "Warmth"
            case .tint: "Tint"
            case .rgb: "Colour Balance"
            case .selectiveColour: "Selective Colour"
            case .brightnessCurve: "Brightness Curve"
            case .definition: "Definition"
            case .noiseReduction: "Noise Reduction"
            case .sharpness: "Sharpness"
            case .vignette: "Vignette"
            }
        }

        public var groupName: String {
            switch self {
            case .exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint: "Light"
            case .saturation, .vibrance, .warmth, .tint: "Colour"
            case .rgb: "Colour Balance"
            case .selectiveColour: "Colour"
            case .brightnessCurve: "Light"
            case .definition, .noiseReduction, .sharpness, .vignette: "Detail"
            }
        }

        /// Exact processing stage in `GradeEngine.adjustPicture`.
        /// Controls in stage 2 commute (linear gains); controls in stage 3 are coupled inside `toneAdjust`.
        public var pipelineStage: Int {
            switch self {
            case .noiseReduction: 1
            case .exposure, .warmth, .tint: 2
            case .highlights, .shadows, .brilliance: 3
            case .contrast: 4
            case .blackPoint: 5
            case .saturation: 6
            case .vibrance: 7
            case .rgb: 8
            case .selectiveColour: 9
            case .brightnessCurve: 10
            case .definition: 11
            case .sharpness: 12
            case .vignette: 13
            }
        }

        public static let sceneControls: Set<Control> = [
            .exposure, .warmth, .tint, .contrast, .highlights, .shadows
        ]

        public static let coupledToneControls: Set<Control> = [
            .highlights, .shadows, .brilliance
        ]

        public func isActive(in picture: PictureAdjustments) -> Bool {
            switch self {
            case .exposure: picture.exposure != 0
            case .brilliance: picture.brilliance != 0
            case .contrast: picture.contrast != 0
            case .highlights: picture.highlights != 0
            case .shadows: picture.shadows != 0
            case .blackPoint: picture.blackPoint != 0
            case .saturation: picture.saturation != 0
            case .vibrance: picture.vibrance != 0
            case .warmth: picture.warmth != 0
            case .tint: picture.tint != 0
            case .rgb: !picture.rgb.isIdentity
            case .selectiveColour: !picture.colours.isEmpty
            case .brightnessCurve: picture.hasBrightnessCurve
            case .definition: picture.definition != 0
            case .noiseReduction: picture.noiseReduction != 0
            case .sharpness: picture.sharpness != 0
            case .vignette: picture.vignette != 0
            }
        }

        fileprivate func extract(from source: inout PictureAdjustments, into destination: inout PictureAdjustments) {
            switch self {
            case .exposure: destination.exposure = source.exposure; source.exposure = 0
            case .brilliance: destination.brilliance = source.brilliance; source.brilliance = 0
            case .contrast: destination.contrast = source.contrast; source.contrast = 0
            case .highlights: destination.highlights = source.highlights; source.highlights = 0
            case .shadows: destination.shadows = source.shadows; source.shadows = 0
            case .blackPoint: destination.blackPoint = source.blackPoint; source.blackPoint = 0
            case .saturation: destination.saturation = source.saturation; source.saturation = 0
            case .vibrance: destination.vibrance = source.vibrance; source.vibrance = 0
            case .warmth: destination.warmth = source.warmth; source.warmth = 0
            case .tint: destination.tint = source.tint; source.tint = 0
            case .rgb: destination.rgb = source.rgb; source.rgb = TonalRGBAdjustments()
            case .selectiveColour: destination.colours = source.colours; source.colours = []
            case .brightnessCurve: destination.curve = source.curve; source.curve = nil
            case .definition: destination.definition = source.definition; source.definition = 0
            case .noiseReduction: destination.noiseReduction = source.noiseReduction; source.noiseReduction = 0
            case .sharpness: destination.sharpness = source.sharpness; source.sharpness = 0
            case .vignette: break
            }
        }
    }

    public struct Entry: Equatable, Sendable {
        public let control: Control
        public let eligible: Bool
        public let reason: String?

        public init(control: Control, eligible: Bool, reason: String?) {
            self.control = control
            self.eligible = eligible
            self.reason = reason
        }
    }

    public struct Plan: Equatable, Sendable {
        public let activeControls: [Entry]
        public let eligibleControls: [Control]
        public let globalOnlyControls: [Entry]
        public var canMoveAny: Bool { !eligibleControls.isEmpty }

        public init(activeControls: [Entry]) {
            self.activeControls = activeControls
            self.eligibleControls = activeControls.filter(\.eligible).map(\.control)
            self.globalOnlyControls = activeControls.filter { !$0.eligible }
        }
    }

    private static func control(for bias: AutoBias.Control) -> Control {
        switch bias {
        case .exposure: .exposure
        case .contrast: .contrast
        case .brilliance: .brilliance
        case .blackPoint: .blackPoint
        case .highlights: .highlights
        case .shadows: .shadows
        case .saturation: .saturation
        case .vibrance: .vibrance
        case .warmth: .warmth
        case .tint: .tint
        }
    }

    private static func control(for shotDelta: ShotPictureDelta.Control) -> Control {
        switch shotDelta {
        case .exposure: .exposure
        case .contrast: .contrast
        case .brilliance: .brilliance
        case .blackPoint: .blackPoint
        case .saturation: .saturation
        case .vibrance: .vibrance
        case .highlights: .highlights
        case .shadows: .shadows
        case .warmth: .warmth
        case .tint: .tint
        case .definition: .definition
        case .noiseReduction: .noiseReduction
        case .sharpness: .sharpness
        case .vignette: .vignette
        }
    }

    private static func forcedGlobalControlSets(in grade: Grade) -> (
        autoBias: Set<Control>,
        shotGrades: Set<Control>,
        postRenderForced: Set<Control>
    ) {
        let autoBiasControls: Set<Control>
        if grade.autoMode != .off, let bias = grade.autoBias, !bias.isEmpty {
            autoBiasControls = Set(bias.offsets.keys.map(Self.control(for:)))
        } else {
            autoBiasControls = []
        }
        var shotGradeControls: Set<Control> = []
        for override in grade.shotGrades.overrides.values {
            if let delta = override.pictureDelta, !delta.isEmpty {
                for control in delta.offsets.keys {
                    shotGradeControls.insert(Self.control(for: control))
                }
            }
        }
        var postRenderForced = autoBiasControls.union(shotGradeControls)
        postRenderForced.remove(.vignette)
        if grade.rendersScene {
            postRenderForced.subtract(Control.sceneControls)
        }
        return (autoBiasControls, shotGradeControls, postRenderForced)
    }

    public static func plan(for grade: Grade) -> Plan {
        let hasSceneLookGain = grade.look != nil && grade.sceneLookGain != nil
        let hasUnresolvedCreativeStyle = grade.look == nil && grade.unresolvedCreativeStyle != nil
        let forced = forcedGlobalControlSets(in: grade)
        let active = Control.allCases.filter { $0.isActive(in: grade.picture) }
        let entries: [Entry] = active.map { control in
            if control == .vignette {
                return Entry(
                    control: .vignette,
                    eligible: false,
                    reason: "Vignette centres on the cropped frame after style layers."
                )
            }
            if hasUnresolvedCreativeStyle {
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "Resolve or clear the missing creative style before moving adjustments to a brush."
                )
            }
            if hasSceneLookGain {
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "This creative style adjusts scene exposure before rendering, so moving controls below it would change the picture."
                )
            }
            if grade.rendersScene && Control.sceneControls.contains(control) {
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "Acts on scene light before tone rendering on Log and Lutty Scene RAW."
                )
            }
            if forced.autoBias.contains(control) {
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "Adjusted by Personal Auto before global controls."
                )
            }
            if forced.shotGrades.contains(control) {
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "Adjusted by per-shot Picture offsets before style layers."
                )
            }
            if let laterForced = Control.allCases.first(where: {
                forced.postRenderForced.contains($0) && $0.pipelineStage > control.pipelineStage
            }) {
                let source = forced.autoBias.contains(laterForced) ? "Personal Auto" : "per-shot Picture offsets"
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "Stays global because \(source) adjusts \(laterForced.title) after \(control.title)."
                )
            }
            if Control.coupledToneControls.contains(control),
               let coupledForced = Control.allCases.first(where: {
                   forced.postRenderForced.contains($0) && Control.coupledToneControls.contains($0)
               }) {
                let source = forced.autoBias.contains(coupledForced) ? "Personal Auto" : "per-shot Picture offsets"
                return Entry(
                    control: control,
                    eligible: false,
                    reason: "Stays global because \(source) adjusts \(coupledForced.title) in the same tone stage."
                )
            }
            return Entry(control: control, eligible: true, reason: nil)
        }
        return Plan(activeControls: entries)
    }

    /// Returns `nil` when moving `selected` from `grade.picture` to `styleLayers[0]` with a filled mask
    /// reproduces exact pre-move pixels; otherwise returns a human-readable explanation.
    public static func validateSelection(_ selected: Set<Control>, in grade: Grade) -> String? {
        guard !selected.isEmpty else {
            return "Select at least one adjustment to move to a brush."
        }
        let plan = self.plan(for: grade)
        let eligible = Set(plan.eligibleControls)
        for entry in plan.globalOnlyControls where selected.contains(entry.control) {
            return entry.reason ?? "\(entry.control.title) has to stay on Whole Picture."
        }
        guard selected.isSubset(of: eligible) else {
            return "Only active eligible adjustments can be moved to a brush."
        }

        let forced = forcedGlobalControlSets(in: grade)
        let keptGlobal = eligible.subtracting(selected).union(forced.postRenderForced)
        if let minSelectedStage = selected.map(\.pipelineStage).min(),
           let laterGlobal = Control.allCases.first(where: { keptGlobal.contains($0) && $0.pipelineStage > minSelectedStage }),
           let earlierSelected = Control.allCases.first(where: { selected.contains($0) && $0.pipelineStage < laterGlobal.pipelineStage }) {
            return "Moving \(earlierSelected.title) while keeping \(laterGlobal.title) global would change the picture because \(laterGlobal.title) runs after \(earlierSelected.title)."
        }

        let activeCoupled = eligible.union(forced.postRenderForced).intersection(Control.coupledToneControls)
        if activeCoupled.count > 1 {
            let movedCoupled = selected.intersection(activeCoupled)
            if !movedCoupled.isEmpty && movedCoupled.count < activeCoupled.count {
                let names = Control.allCases.filter(activeCoupled.contains).map(\.title).joined(separator: ", ")
                return "\(names) act together in the same tone stage and must move together or stay global together."
            }
        }
        return nil
    }

    public static func move(
        _ selected: Set<Control>,
        in grade: Grade,
        fillMask: Bool = false,
        layerName: String = "Adjustment Brush",
        layerID: UUID = UUID(),
        promotedLookID: UUID = UUID(),
        lookStyleKey: String? = nil
    ) throws -> (grade: Grade, layerID: UUID) {
        if let reason = validateSelection(selected, in: grade) {
            throw LuttyError.message(reason)
        }
        var next = grade
        if let look = grade.look {
            let resolvedKey: String
            if let explicit = lookStyleKey, !explicit.isEmpty {
                resolvedKey = explicit
            } else if let stock = look.stockLook {
                resolvedKey = stock.rawValue
            } else if let path = grade.layerStyles.first(where: { $0.value.id == look.id })?.key {
                resolvedKey = path
            } else {
                throw LuttyError.message("Import the style \(look.title) before moving adjustments below it.")
            }
            if look.kind != .stock, next.layerStyles[resolvedKey] == nil {
                next.layerStyles[resolvedKey] = look
            }
            let promoted = StyleLayerDecision(
                id: promotedLookID,
                name: look.title,
                styleKey: resolvedKey,
                strength: grade.lookStrength,
                enabled: true,
                mask: .whole
            )
            next.styleLayers.insert(promoted, at: 0)
            next.look = nil
            next.unresolvedCreativeStyle = nil
            next.strength = 1
        }
        var moved = PictureAdjustments()
        for control in Control.allCases where selected.contains(control) {
            control.extract(from: &next.picture, into: &moved)
        }
        let trimmed = layerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Adjustment Brush" : trimmed
        let brush = StyleLayerDecision.adjustmentBrush(
            id: layerID,
            name: title,
            adjustments: moved,
            mask: fillMask ? .inverseBrush : .brush,
            strength: 1
        )
        next.styleLayers.insert(brush, at: 0)
        return (next, layerID)
    }
}
