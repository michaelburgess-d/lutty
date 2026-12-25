import CryptoKit
import Foundation

public enum RecipeGroup: String, CaseIterable, Codable, Hashable, Sendable {
    case styles, picture, crop, auto, audio, text, match, retouch, source

    public var title: String {
        switch self {
        case .styles: "Styles and Masks"
        case .picture: "Picture Adjustments"
        case .crop: "Crop"
        case .auto: "Normalise Source"
        case .audio: "Audio"
        case .text: "Text and Watermarks"
        case .match: "Shot Match"
        case .retouch: "Retouch Spots & Strokes"
        case .source: "Input Profile"
        }
    }

    public var summary: String {
        switch self {
        case .styles: "Creative look and style layers"
        case .picture: "Picture adjustments and video stabilisation"
        case .crop: "Aspect ratio, crop framing, and geometry"
        case .auto: "Normalise Source mode and remembered tweaks"
        case .audio: "Audio gain, EQ, noise reduction, and loudness"
        case .text: "Text overlays and watermarks"
        case .match: "Shot Match colour and tone layer"
        case .retouch: "Retouch spots and brush/patch strokes"
        case .source: "Input Profile, Rendering, and Technical Look LUT"
        }
    }
}

public struct PortableEditRecipe: Codable, Equatable, Identifiable, Sendable {
    /// Source profile payload for version 10 `.source` recipes (Input Profile, Log Rendering, Technical Look LUT).
    public struct SourcePayload: Codable, Equatable, Sendable {
        public var input: InputProfile
        public var rendering: LogRendering
        public var technicalLook: String?
        public var technicalLookHash: String?

        public init(
            input: InputProfile,
            rendering: LogRendering = .standard,
            technicalLook: String? = nil,
            technicalLookHash: String? = nil
        ) {
            self.input = input
            self.rendering = rendering
            self.technicalLook = technicalLook
            self.technicalLookHash = technicalLookHash
        }
    }

    /// Version 2 adds the creative slot and preset LUT dependencies. Version 3 adds text and the copy-and-paste
    /// behavior for Crop and Auto. Version 4 adds a saved Personal Auto offset. Version 5 adds smart masks on
    /// style layers and Shot Match. Version 6 adds adjustment brush layers and tonal-range RGB controls.
    /// Version 7 adds optional video stabilisation settings under Picture.
    /// Version 8 adds Depth Effects (Lens Blur & Atmospheric Haze) and Depth Masks.
    /// Version 9 adds optional Retouch spots and brush/patch operations under the `.retouch` group.
    /// Version 10 adds optional Clip Motion keyframes, creative Video FX spans, time-ranged Style Layers,
    /// styled/animated Text overlay properties, and optional Source Profile settings (Input Profile, Log Rendering,
    /// Technical Look LUT) under `.source`.
    /// New recipes use the oldest format that can represent their edits.
    public static let currentVersion = 10
    package static let defaultCopyGroups: Set<RecipeGroup> = [.styles, .picture, .auto, .match]

    public let id: UUID
    public var name: String
    public private(set) var version: Int

    private var styleLayers: [StyleLayerDecision]?
    private var picture: PictureAdjustments?
    /// Video stabilisation settings (version 7, Picture group). Raw motion tracks are never persisted.
    private var stabilisation: StabilisationSettings?
    /// Keyframed clip motion (version 10, Picture group). Omitted when neutral.
    private var clipMotion: ClipMotion?
    /// Creative video FX spans (version 10, Styles group). Omitted when empty.
    private var videoFX: [VideoFXSpan]?
    private var crop: Crop?
    private var auto: AutoMode?
    private var autoBias: AutoBiasChange?
    private var audio: AudioEdits?
    private var text: [TextOverlay]?
    /// Editable Shot Match layer (version 5). Omitted when nil so v1–v4 recipes keep their exact shape.
    private var shotMatch: ShotMatchLayer?
    /// Legacy retouch spots and Plan 14 retouch brush/patch operations (version 9, `.retouch` group).
    private var retouch: [RetouchSpot]?
    private var retouchOperations: [RetouchOperation]?
    /// Source Profile settings (version 10, `.source` group). Omitted when nil so v1–v9 recipes keep their exact shape.
    public private(set) var source: SourcePayload?
    /// Captures strict decode validation errors for `shotMatch` so `prepared(...)` rejects out-of-range values.
    private var shotMatchValidationError: String? = nil
    /// Copy uses the aspect choice alone and invalidates any measured Auto adjustment on the target.
    private var copiedEdits: Bool?
    private var references: [String: String]?
    /// The creative style slot (version 2). A darktable exposure at its head runs on scene light ahead of the
    /// rendering, so it is not the same edit as a style layer. Version 1 recipes folded it into the first layer.
    private var look: CreativeSlot?
    /// For each recorded preset fingerprint, the LUTs it references, by the reference the preset writes, with the
    /// fingerprint of the content baked into the look or `Cube.unavailableLUT` (version 2).
    private var lutDependencies: [String: [String: String]]?

    private enum CodingKeys: String, CodingKey {
        case id, name, version, styleLayers, picture, stabilisation, clipMotion, videoFX, crop, auto, autoBias, audio, text, shotMatch
        case retouch, retouchOperations, source
        case copiedEdits, references, look, lutDependencies
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        name = try fields.decode(String.self, forKey: .name)
        version = try fields.decode(Int.self, forKey: .version)
        styleLayers = try fields.decodeIfPresent([StyleLayerDecision].self, forKey: .styleLayers)
        picture = try fields.decodeIfPresent(PictureAdjustments.self, forKey: .picture)
        stabilisation = try fields.decodeIfPresent(StabilisationSettings.self, forKey: .stabilisation)
        clipMotion = try fields.decodeIfPresent(ClipMotion.self, forKey: .clipMotion)
        videoFX = try fields.decodeIfPresent([VideoFXSpan].self, forKey: .videoFX)
        crop = try fields.decodeIfPresent(Crop.self, forKey: .crop)
        auto = try fields.decodeIfPresent(AutoMode.self, forKey: .auto)
        autoBias = try AutoBiasChange(from: fields, forKey: .autoBias)
        audio = try fields.decodeIfPresent(AudioEdits.self, forKey: .audio)
        text = try fields.decodeIfPresent([TextOverlay].self, forKey: .text)
        if let decodedMatch = try fields.decodeIfPresent(StrictShotMatchLayer.self, forKey: .shotMatch) {
            shotMatch = decodedMatch.layer
            shotMatchValidationError = decodedMatch.validationError
        } else {
            shotMatch = nil
            shotMatchValidationError = nil
        }
        retouch = try fields.decodeIfPresent([RetouchSpot].self, forKey: .retouch)
        retouchOperations = try fields.decodeIfPresent([RetouchOperation].self, forKey: .retouchOperations)
        source = try fields.decodeIfPresent(SourcePayload.self, forKey: .source)
        copiedEdits = try fields.decodeIfPresent(Bool.self, forKey: .copiedEdits)
        references = try fields.decodeIfPresent([String: String].self, forKey: .references)
        look = try fields.decodeIfPresent(CreativeSlot.self, forKey: .look)
        lutDependencies = try fields.decodeIfPresent([String: [String: String]].self, forKey: .lutDependencies)
        // A newer envelope without its newer features can still be written in an older format.
        if version == 10 && source == nil && !usesV10VideoFXOrMotion {
            version = 9
        }
        if version == 9 && retouch == nil && retouchOperations == nil {
            version = 8
        }
        if version == 8 && !usesDepth && retouch == nil && retouchOperations == nil {
            if stabilisation != nil {
                version = 7
            } else if usesAdjustmentLayers || usesTonalRGB {
                version = 6
            } else if usesSmartMasks || shotMatch != nil {
                version = 5
            } else if autoBias != nil {
                version = 4
            } else if text != nil || copiedEdits != nil {
                version = 3
            } else {
                version = look == nil && lutDependencies == nil ? 1 : 2
            }
        } else if version == 7 && stabilisation == nil && !usesDepth && retouch == nil && retouchOperations == nil {
            if usesAdjustmentLayers || usesTonalRGB {
                version = 6
            } else if usesSmartMasks || shotMatch != nil {
                version = 5
            } else if autoBias != nil {
                version = 4
            } else if text != nil || copiedEdits != nil {
                version = 3
            } else {
                version = look == nil && lutDependencies == nil ? 1 : 2
            }
        } else if version == 6 && !usesAdjustmentLayers && !usesTonalRGB {
            if usesSmartMasks || shotMatch != nil {
                version = 5
            } else if autoBias != nil {
                version = 4
            } else if text != nil || copiedEdits != nil {
                version = 3
            } else {
                version = look == nil && lutDependencies == nil ? 1 : 2
            }
        } else if version == 5 && !usesSmartMasks && shotMatch == nil {
            if autoBias != nil {
                version = 4
            } else if text != nil || copiedEdits != nil {
                version = 3
            } else {
                version = look == nil && lutDependencies == nil ? 1 : 2
            }
        } else if version == 4 && autoBias == nil {
            if text != nil || copiedEdits != nil {
                version = 3
            } else {
                version = look == nil && lutDependencies == nil ? 1 : 2
            }
        }
    }

    private var usesSmartMasks: Bool {
        styleLayers?.contains(where: { $0.mask == .smart || $0.smartMask != nil }) == true
    }

    private var usesAdjustmentLayers: Bool {
        styleLayers?.contains(where: \.isAdjustmentLayer) == true
    }

    private var usesTonalRGB: Bool {
        picture?.rgb.isIdentity == false ||
            styleLayers?.contains(where: { $0.adjustments?.rgb.isIdentity == false }) == true
    }

    private var usesDepth: Bool {
        picture?.hasDepthEffects == true ||
            picture?.depth != nil ||
            styleLayers?.contains(where: { $0.smartMask?.kind == .depth }) == true
    }

    private var usesV10VideoFXOrMotion: Bool {
        (clipMotion?.isNeutral == false)
            || (videoFX?.isEmpty == false)
            || (styleLayers?.contains(where: { $0.isTimeRanged || $0.blendMode != .normal }) == true)
            || (text?.contains(where: { $0.hasAnimation || $0.backingStyle != .none || $0.strokeWidth > 0 || $0.shadowOpacity > 0 }) == true)
    }

    public var hasPointFocusDepth: Bool {
        guard let blur = picture?.depth?.blur, !blur.isIdentity else { return false }
        return blur.focusMode == .point
    }

    package var hasDepthEffects: Bool {
        picture?.depth.map { !$0.isIdentity } ?? false
    }

    package var hasDepthSmartMasks: Bool {
        styleLayers?.contains(where: { $0.enabled && $0.mask == .smart && $0.smartMask?.kind == .depth }) == true
    }

    public var hasClickSmartMasks: Bool {
        styleLayers?.contains(where: { $0.mask == .smart && $0.smartMask?.kind == .click }) == true
    }

    public var hasObjectSmartMasks: Bool {
        styleLayers?.contains(where: { $0.mask == .smart && $0.smartMask?.kind == .object }) == true
    }

    private struct CreativeSlot: Codable, Equatable, Sendable {
        let name: String
        var styleKey: String
        let strength: Double
    }

    private struct Crop: Codable, Equatable, Sendable {
        let aspect: String
        let rectangle: CGRect?
        var customRatio: Double?
        var variants: [String: CGRect]?
        /// Absent in recipes written before geometry existed, which leave the picture unrotated.
        var geometry: PictureGeometry?
        /// When true, re-run Auto Frame per asset instead of stamping saved geometry numbers.
        var autoFrame: Bool?
    }

    public var usesAutoFrame: Bool { crop?.autoFrame == true }

    public var usesImportedStyles: Bool {
        let keys = (styleLayers?.compactMap(\.styleKey) ?? []) + (look.map { [$0.styleKey] } ?? [])
        return keys.contains { StockLook(rawValue: $0) == nil }
    }

    public var groups: Set<RecipeGroup> {
        var groups: Set<RecipeGroup> = []
        if styleLayers != nil || look != nil { groups.insert(.styles) }
        if picture != nil || stabilisation != nil { groups.insert(.picture) }
        if crop != nil { groups.insert(.crop) }
        if auto != nil { groups.insert(.auto) }
        if audio != nil { groups.insert(.audio) }
        if text != nil { groups.insert(.text) }
        if shotMatch != nil { groups.insert(.match) }
        if retouch != nil || retouchOperations != nil { groups.insert(.retouch) }
        if source != nil { groups.insert(.source) }
        return groups
    }

    /// Style layers safe to carry onto other media (Plan 15 C2): smart-mask configs go through
    /// `SmartMaskEditing.portable` (no instance picks, analysis `sourceTime`, tracked or excluded
    /// segment IDs, or per-prompt timestamps), every brush stroke and brush motion track is dropped
    /// because both paint one clip's exact pixels, and — for copied edits — static `.brush` and
    /// `.inverseBrush` layers are omitted entirely rather than silently promoted to `.whole`
    /// full-frame grades. Saved recipes keep brush layers as empty shells to repaint per file.
    public static func sanitizedStyleLayers(
        _ layers: [StyleLayerDecision],
        copyingEdits: Bool
    ) -> [StyleLayerDecision] {
        layers.compactMap { layer in
            if copyingEdits && layer.mask.usesBrush { return nil }
            var portableLayer = SmartMaskEditing.portable(layer)
            portableLayer.strokes = []
            portableLayer.brushTrack = nil
            portableLayer.smartMask?.excludedSegments = []
            return portableLayer
        }
    }

    public init(name: String, grade: Grade, groups: Set<RecipeGroup>, autoFrame: Bool = false) throws {
        try self.init(name: name, grade: grade, groups: groups, autoFrame: autoFrame, copyingEdits: false)
    }

    /// Capture the portable groups so callers can choose which to paste after copying.
    package init(copyingEditsFrom grade: Grade, groups: Set<RecipeGroup> = Set(RecipeGroup.allCases)) throws {
        try self.init(name: "Copied Edits", grade: grade, groups: groups, autoFrame: false, copyingEdits: true)
    }

    private init(name: String, grade: Grade, groups: Set<RecipeGroup>, autoFrame: Bool, copyingEdits: Bool) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !groups.isEmpty else {
            throw LuttyError.message("Name the recipe and select at least one edit group.")
        }
        id = UUID()
        self.name = title
        version = 1
        if copyingEdits && (groups.contains(.crop) || groups.contains(.auto)) { copiedEdits = true }
        if groups.contains(.text) {
            try Self.validateText(grade.textOverlays)
            text = grade.textOverlays
            if grade.textOverlays.contains(where: { $0.hasAnimation || $0.backingStyle != .none || $0.strokeWidth > 0 || $0.shadowOpacity > 0 }) {
                version = max(version, 10)
            }
        }
        if text != nil || copiedEdits != nil { version = max(version, 3) }
        if groups.contains(.picture) {
            guard grade.picture.isValid else {
                throw LuttyError.message("The recipe's picture adjustments are out of range.")
            }
            picture = grade.picture.normalized()
            if !grade.picture.rgb.isIdentity { version = max(version, 6) }
            if !grade.stabilisation.isDefault {
                guard grade.stabilisation.isValid else {
                    throw LuttyError.message("The recipe's stabilisation settings are out of range.")
                }
                stabilisation = grade.stabilisation
                version = max(version, 7)
            }
            if !grade.clipMotion.isNeutral {
                clipMotion = grade.clipMotion
                version = max(version, 10)
            }
            if grade.picture.hasDepthEffects { version = max(version, 8) }
        }
        if groups.contains(.crop) {
            crop = Crop(aspect: grade.crop.rawValue,
                        rectangle: autoFrame || copyingEdits ? nil : grade.cropRectangle,
                        customRatio: grade.crop == .custom ? grade.effectiveCropRatio : nil,
                        variants: copyingEdits || grade.cropVariants.isEmpty ? nil : grade.cropVariants,
                        geometry: (autoFrame || copyingEdits || grade.geometry.isIdentity) ? nil : grade.geometry.normalized,
                        autoFrame: autoFrame ? true : nil)
        }
        if groups.contains(.auto) {
            auto = grade.autoMode
            // As in older recipes, capturing Auto without an offset leaves the target's offset alone.
            if let bias = grade.autoBias {
                autoBias = AutoBiasChange(value: bias)
                version = max(version, 4)
            }
        }
        if groups.contains(.audio) {
            var portableAudio = grade.audio
            portableAudio.voiceReplacements = []
            audio = portableAudio
        }
        if groups.contains(.match), let match = grade.shotMatch {
            shotMatch = match
            version = max(version, 5)
        }
        if groups.contains(.retouch) {
            if !grade.retouch.isEmpty || !grade.retouchOperations.isEmpty {
                try Self.validateRetouchSpots(grade.retouch)
                try RetouchOperation.validateList(grade.retouchOperations)
                retouch = grade.retouch
                retouchOperations = grade.retouchOperations
                version = max(version, 9)
            }
        }
        if groups.contains(.source) {
            var techTitle: String? = nil
            var techHash: String? = nil
            if let tech = grade.technicalLook {
                techTitle = tech.title
                if let path = grade.layerStyles.first(where: { $0.value.id == tech.id })?.key {
                    let url = URL(fileURLWithPath: path)
                    techHash = try? Self.styleFingerprint(of: url)
                }
            } else if let unresolved = grade.unresolvedTechnicalStyle, !unresolved.isEmpty {
                techTitle = unresolved
            }
            source = SourcePayload(
                input: grade.input,
                rendering: grade.rendering,
                technicalLook: techTitle,
                technicalLookHash: techHash
            )
            version = max(version, 10)
        }
        guard groups.contains(.styles) else {
            if groups == [.match], shotMatch == nil {
                throw LuttyError.message("This item has no Shot Match to include in the recipe.")
            }
            if groups == [.retouch], retouch == nil, retouchOperations == nil {
                throw LuttyError.message("This item has no retouch edits to include in the recipe.")
            }
            return
        }

        var slot: CreativeSlot?
        if let look = grade.look {
            let key: String
            if look.kind == .stock, let stock = StockLook(name: look.title) {
                key = stock.rawValue
            } else if let path = grade.layerStyles.first(where: { $0.value.id == look.id })?.key {
                key = path
            } else {
                throw LuttyError.message("Import the style \(look.title) before including it in a portable recipe.")
            }
            slot = CreativeSlot(name: look.title, styleKey: key, strength: grade.lookStrength)
        }

        var keys: [String: String] = [:]
        var titles: [String: String] = [:]
        var dependencies: [String: [String: String]] = [:]
        func portable(_ key: String) throws -> String {
            if StockLook(rawValue: key) != nil { return key }
            if let cached = keys[key] { return cached }
            let url = URL(fileURLWithPath: key)
            let title = grade.layerStyles[key]?.title ?? url.deletingPathExtension().lastPathComponent
            let fingerprint = try Self.styleFingerprint(of: url)
            // A style that is not loaded has no content to record; it matches on its file alone, as in version 1.
            if let luts = grade.layerStyles[key]?.lutDependencies, !luts.isEmpty { dependencies[fingerprint] = luts }
            keys[key] = fingerprint
            titles[fingerprint] = title
            return fingerprint
        }
        for layer in grade.styleLayers {
            try SmartMaskEditing.validate(layer)
            try layer.validateAdjustmentLayer()
        }
        var layers = Self.sanitizedStyleLayers(grade.styleLayers, copyingEdits: copyingEdits)
        for index in layers.indices {
            if let key = layers[index].styleKey { layers[index].styleKey = try portable(key) }
        }
        if let key = slot?.styleKey { slot?.styleKey = try portable(key) }
        styleLayers = layers
        look = slot
        if !grade.videoFX.isEmpty {
            videoFX = grade.videoFX
            version = max(version, 10)
        }
        if !titles.isEmpty { references = titles }
        if !dependencies.isEmpty { lutDependencies = dependencies }
        if version == 1 && (look != nil || lutDependencies != nil) { version = 2 }
        if layers.contains(where: { $0.mask == .smart }) { version = max(version, 5) }
        if usesAdjustmentLayers || usesTonalRGB { version = max(version, 6) }
        if usesDepth { version = max(version, 8) }
        if layers.contains(where: { $0.isTimeRanged || $0.blendMode != .normal }) { version = max(version, 10) }
    }

    public func prepared(groups requestedGroups: Set<RecipeGroup>, availableStyles: [String: Cube]) throws -> Prepared {
        try prepared(groups: requestedGroups, stylePaths: Array(availableStyles.keys)) { availableStyles[$0] }
    }

    public func prepared(groups requestedGroups: Set<RecipeGroup>, stylePaths: [String],
                         loadStyle: (String) throws -> Cube?) throws -> Prepared {
        guard (1...Self.currentVersion).contains(version) else {
            throw LuttyError.message("This recipe requires a newer version of Lutty.")
        }
        guard version >= 2 || (look == nil && lutDependencies == nil) else {
            throw LuttyError.message("The recipe's creative style and LUT records need a version 2 recipe.")
        }
        guard version >= 3 || (text == nil && copiedEdits == nil) else {
            throw LuttyError.message("The recipe's text and copied framing or Auto settings need a version 3 recipe.")
        }
        if autoBias != nil {
            guard version >= 4 else {
                throw LuttyError.message("A Personal Auto offset needs a version 4 recipe.")
            }
            guard auto != nil else {
                throw LuttyError.message("A Personal Auto offset needs the recipe's Auto group.")
            }
        }
        guard version >= 5 || !usesSmartMasks else {
            throw LuttyError.message("Smart masks need a version 5 recipe.")
        }
        if let shotMatch {
            guard version >= 5 else {
                throw LuttyError.message("A Shot Match layer needs a version 5 recipe.")
            }
            if let shotMatchValidationError {
                throw LuttyError.message(shotMatchValidationError)
            }
            try ShotMatchAutomation.validateLayerBounds(shotMatch)
        }
        guard version >= 6 || !usesAdjustmentLayers else {
            throw LuttyError.message("Adjustment layers need a version 6 recipe.")
        }
        guard version >= 6 || !usesTonalRGB else {
            throw LuttyError.message("Tonal RGB adjustments need a version 6 recipe.")
        }
        guard version >= 7 || stabilisation == nil else {
            throw LuttyError.message("Video stabilisation settings need a version 7 recipe.")
        }
        guard version >= 8 || !usesDepth else {
            throw LuttyError.message("Depth effects and depth masks need a version 8 recipe.")
        }
        guard version >= 9 || (retouch == nil && retouchOperations == nil) else {
            throw LuttyError.message("Retouch spots and strokes need a version 9 recipe.")
        }
        guard version >= 10 || source == nil else {
            throw LuttyError.message("Source profile settings need a version 10 recipe.")
        }
        guard version >= 10 || !usesV10VideoFXOrMotion else {
            throw LuttyError.message("Clip motion, video FX, time-ranged layers, and animated text need a version 10 recipe.")
        }
        let groups = groups.intersection(requestedGroups)
        guard !groups.isEmpty else { throw LuttyError.message("This recipe has none of the selected edit groups.") }
        var layers: [StyleLayerDecision]?
        var creative: Prepared.Creative?
        var resolvedStyles: [String: Cube] = [:]
        if groups.contains(.styles) {
            let recorded = styleLayers ?? []
            for layer in recorded {
                try SmartMaskEditing.validate(layer)
                try layer.validateAdjustmentLayer()
            }
            // Recipes saved by older builds can still carry clip-specific brush strokes and mask
            // timestamps; sanitize on the way out as well so applying one never stamps them.
            let portableRecorded = Self.sanitizedStyleLayers(recorded, copyingEdits: copiedEdits == true)
            if let look {
                guard look.strength.isFinite, (0...1).contains(look.strength) else {
                    throw LuttyError.message("The recipe's style strength is out of range.")
                }
            }
            let keys = portableRecorded.compactMap(\.styleKey) + (look.map { [$0.styleKey] } ?? [])
            let dependencies = Set(keys.filter { StockLook(rawValue: $0) == nil })
            var paths: [String: String] = [:]
            var differing: Set<String> = []
            if !dependencies.isEmpty {
                for path in stylePaths.sorted() {
                    try Task.checkCancellation()
                    guard let fingerprint = try? Self.styleFingerprint(of: URL(fileURLWithPath: path)),
                          dependencies.contains(fingerprint), paths[fingerprint] == nil,
                          let style = try loadStyle(path) else { continue }
                    // A preset bakes the LUTs it names from the library in, so the same preset file renders
                    // differently when those LUTs differ. Version 1 recipes did not record them.
                    if let expected = lutDependencies?[fingerprint], style.lutDependencies != expected {
                        differing.insert(fingerprint)
                        continue
                    }
                    paths[fingerprint] = path
                    resolvedStyles[path] = style
                    if paths.count == dependencies.count { break }
                }
                let unresolved = dependencies.subtracting(paths.keys)
                let changed = unresolved.intersection(differing).sorted().map { references?[$0] ?? $0 }
                guard changed.isEmpty else {
                    throw LuttyError.message("The library's LUTs for the recipe styles differ from those the recipe " +
                                             "was saved with: \(changed.joined(separator: ", ")).")
                }
                let missing = unresolved.sorted().map { references?[$0] ?? $0 }
                guard missing.isEmpty else {
                    throw LuttyError.message("Import the missing recipe styles: \(missing.joined(separator: ", ")).")
                }
            }
            func local(_ key: String) -> String { paths[key] ?? key }
            if styleLayers != nil {
                layers = portableRecorded.map { item in
                    var layer = item
                    if let key = layer.styleKey { layer.styleKey = local(key) }
                    return layer
                }
            } else {
                layers = []
            }
            if let look {
                let key = local(look.styleKey)
                guard let style = StockLook(rawValue: key).map(Cube.init(stock:)) ?? resolvedStyles[key] else {
                    throw LuttyError.message("Import the missing recipe styles: \(look.name).")
                }
                creative = .init(style: style, strength: look.strength)
            }
        }
        var framing: Prepared.Framing?
        if groups.contains(.crop), let crop {
            guard let aspect = FrameCrop(rawValue: crop.aspect),
                  crop.rectangle.map(CropGeometry.isValid) ?? true,
                  crop.customRatio.map({ $0.isFinite && FrameCrop.customRatioRange.contains($0) }) ?? true,
                  crop.variants?.values.allSatisfy(CropGeometry.isValid) ?? true,
                  crop.geometry?.isValid ?? true else {
                throw LuttyError.message("The recipe's crop is invalid.")
            }
            framing = .init(aspect: aspect, rectangle: crop.rectangle, customRatio: crop.customRatio,
                            variants: crop.variants ?? [:], geometry: crop.geometry ?? PictureGeometry(),
                            autoFrame: crop.autoFrame == true && copiedEdits != true,
                            aspectOnly: copiedEdits == true)
        }
        if groups.contains(.picture), let picture {
            guard picture.isValid
                    && picture.colours.allSatisfy(\.hasValidBounds)
                    && (picture.curve?.hasValidBounds ?? true)
                    && (picture.depth?.hasValidBounds ?? true) else {
                throw LuttyError.message("The recipe's picture adjustments are out of range.")
            }
        }
        let resolvedStabilisation = groups.contains(.picture) ? stabilisation : nil
        if let resolvedStabilisation {
            guard resolvedStabilisation.isValid else {
                throw LuttyError.message("The recipe's stabilisation settings are out of range.")
            }
        }
        let sound: AudioEdits? = groups.contains(.audio) ? audio.map {
            var portable = $0
            portable.voiceReplacements = []
            return portable
        } : nil
        guard sound?.isValid ?? true else { throw LuttyError.message("The recipe's audio adjustments are out of range.") }
        let overlays = groups.contains(.text) ? text : nil
        if let overlays { try Self.validateText(overlays) }
        let resolvedMatch = groups.contains(.match) ? shotMatch : nil
        let hasRetouchPayload = groups.contains(.retouch) && (retouch != nil || retouchOperations != nil)
        let resolvedRetouch = hasRetouchPayload ? (retouch ?? []) : nil
        if let resolvedRetouch { try Self.validateRetouchSpots(resolvedRetouch) }
        let resolvedRetouchOperations = hasRetouchPayload ? (retouchOperations ?? []) : nil
        if let resolvedRetouchOperations { try RetouchOperation.validateList(resolvedRetouchOperations) }
        var resolvedSource: Prepared.Source?
        if groups.contains(.source), let source {
            var resolvedTechnical: Cube? = nil
            var unresolvedTechnical: String? = nil
            if source.technicalLook != nil || source.technicalLookHash != nil {
                var matchedPath: String?
                if let hash = source.technicalLookHash {
                    for path in stylePaths.sorted() {
                        try Task.checkCancellation()
                        guard let fingerprint = try? Self.styleFingerprint(of: URL(fileURLWithPath: path)),
                              fingerprint == hash,
                              let style = try loadStyle(path),
                              style.canBeTechnical else { continue }
                        matchedPath = path
                        resolvedTechnical = style
                        resolvedStyles[path] = style
                        break
                    }
                }
                if resolvedTechnical == nil, let wanted = source.technicalLook {
                    for path in stylePaths.sorted() {
                        try Task.checkCancellation()
                        let url = URL(fileURLWithPath: path)
                        let fileName = url.lastPathComponent
                        let stem = url.deletingPathExtension().lastPathComponent
                        if let style = try? loadStyle(path), style.canBeTechnical,
                           style.title == wanted || fileName == wanted || stem == wanted || path == wanted {
                            matchedPath = path
                            resolvedTechnical = style
                            resolvedStyles[path] = style
                            break
                        }
                    }
                }
                if matchedPath == nil {
                    unresolvedTechnical = source.technicalLook ?? source.technicalLookHash
                }
            }
            resolvedSource = Prepared.Source(
                input: source.input,
                rendering: source.rendering,
                technicalLook: resolvedTechnical,
                unresolvedTechnicalStyle: unresolvedTechnical
            )
        }
        return Prepared(layers: layers, creative: creative, styles: resolvedStyles,
                        picture: groups.contains(.picture) ? picture : nil,
                        stabilisation: resolvedStabilisation,
                        clipMotion: groups.contains(.picture) ? clipMotion : nil,
                        videoFX: groups.contains(.styles) ? videoFX : nil,
                        framing: framing, auto: groups.contains(.auto) ? auto : nil,
                        autoBias: groups.contains(.auto) ? autoBias : nil, audio: sound,
                        text: overlays, shotMatch: resolvedMatch,
                        retouch: resolvedRetouch, retouchOperations: resolvedRetouchOperations,
                        source: resolvedSource,
                        resetsAutoAdjustment: copiedEdits == true)
    }

    public func applying(to grade: Grade, groups: Set<RecipeGroup>, availableStyles: [String: Cube]) throws -> Grade {
        try prepared(groups: groups, availableStyles: availableStyles).applying(to: grade)
    }

    public struct Prepared: Sendable {
        fileprivate struct Framing: Sendable {
            let aspect: FrameCrop
            let rectangle: CGRect?
            let customRatio: Double?
            let variants: [String: CGRect]
            let geometry: PictureGeometry
            let autoFrame: Bool
            let aspectOnly: Bool
        }

        fileprivate struct Creative: Sendable {
            let style: Cube
            let strength: Double
        }

        fileprivate struct Source: Sendable {
            let input: InputProfile
            let rendering: LogRendering
            let technicalLook: Cube?
            let unresolvedTechnicalStyle: String?

            func applies(mediaIsVideo: Bool?, sourceURL: URL?) -> Bool {
                if let sourceURL {
                    return input.supported(for: sourceURL) == input
                }
                guard let mediaIsVideo else { return true }
                if mediaIsVideo {
                    return input != .cameraRaw
                }
                return !input.requiresVideo
            }
        }

        fileprivate let layers: [StyleLayerDecision]?
        fileprivate let creative: Creative?
        fileprivate let styles: [String: Cube]
        fileprivate let picture: PictureAdjustments?
        fileprivate let stabilisation: StabilisationSettings?
        fileprivate let clipMotion: ClipMotion?
        fileprivate let videoFX: [VideoFXSpan]?
        fileprivate let framing: Framing?
        fileprivate let auto: AutoMode?
        fileprivate let autoBias: AutoBiasChange?
        fileprivate let audio: AudioEdits?
        fileprivate let text: [TextOverlay]?
        fileprivate let shotMatch: ShotMatchLayer?
        fileprivate let retouch: [RetouchSpot]?
        fileprivate let retouchOperations: [RetouchOperation]?
        fileprivate let source: Source?
        fileprivate let resetsAutoAdjustment: Bool

        public var runsAutoFrame: Bool { framing?.autoFrame == true }
        package var refitsCrop: Bool { framing?.aspectOnly == true }

        package func applicableGroups(isVideo: Bool) -> Set<RecipeGroup> {
            applicableGroups(isVideo: isVideo, sourceURL: nil)
        }

        package func applicableGroups(isVideo: Bool, sourceURL: URL?) -> Set<RecipeGroup> {
            var groups: Set<RecipeGroup> = []
            if layers != nil || (videoFX != nil && isVideo) { groups.insert(.styles) }
            if picture != nil || ((stabilisation != nil || clipMotion != nil) && isVideo) { groups.insert(.picture) }
            if framing != nil { groups.insert(.crop) }
            if auto != nil { groups.insert(.auto) }
            if audio != nil && isVideo { groups.insert(.audio) }
            if text != nil { groups.insert(.text) }
            if shotMatch != nil { groups.insert(.match) }
            if retouch != nil || retouchOperations != nil { groups.insert(.retouch) }
            if let source, source.applies(mediaIsVideo: isVideo, sourceURL: sourceURL) {
                groups.insert(.source)
            }
            return groups
        }

        /// The target's own settings outside the recipe's groups are kept, including saved per-aspect crops when
        /// the recipe's crop has none.
        public func applying(to existing: Grade) -> Grade {
            applying(to: existing, mediaIsVideo: nil, sourceURL: nil)
        }

        public func applying(to existing: Grade, isVideo: Bool) -> Grade {
            applying(to: existing, mediaIsVideo: isVideo, sourceURL: nil)
        }

        public func applying(to existing: Grade, sourceURL: URL) -> Grade {
            applying(to: existing, mediaIsVideo: GradeEngine.isVideo(sourceURL), sourceURL: sourceURL)
        }

        private func applying(to existing: Grade, mediaIsVideo: Bool?, sourceURL: URL?) -> Grade {
            let includeVideoOnly = mediaIsVideo ?? true
            var grade = existing
            if let source, source.applies(mediaIsVideo: mediaIsVideo, sourceURL: sourceURL) {
                grade.input = source.input
                grade.rendering = source.rendering
                if source.input.isLog {
                    if let technicalLook = source.technicalLook {
                        grade.technicalLook = technicalLook
                        grade.layerStyles.merge(styles) { _, resolved in resolved }
                    } else if let unresolved = source.unresolvedTechnicalStyle {
                        grade.technicalLook = nil
                        grade.unresolvedTechnicalStyle = unresolved
                    } else {
                        grade.technicalLook = nil
                    }
                } else {
                    grade.technicalLook = nil
                }
            }
            if let layers {
                grade.look = creative?.style
                grade.strength = creative?.strength ?? 1
                grade.styleLayers = layers
                grade.layerStyles.merge(styles) { _, resolved in resolved }
            }
            if let picture { grade.picture = picture }
            if let stabilisation, includeVideoOnly {
                grade.stabilisation = stabilisation
                grade.stabilisationSolution = nil
            }
            if let clipMotion, includeVideoOnly {
                grade.clipMotion = clipMotion
            }
            if let videoFX, includeVideoOnly {
                grade.videoFX = videoFX
            }
            if let audio, includeVideoOnly {
                let keptReplacements = grade.audio.voiceReplacements
                grade.audio = audio
                grade.audio.voiceReplacements = keptReplacements
            }
            if let text { grade.textOverlays = text }
            if let shotMatch { grade.shotMatch = shotMatch }
            if let retouch {
                grade.retouch = (mediaIsVideo == false)
                    ? retouch.filter { !$0.isTimed }
                    : retouch
            }
            if let retouchOperations {
                grade.retouchOperations = (mediaIsVideo == false)
                    ? retouchOperations.filter { !$0.isTimed }
                    : retouchOperations
            }
            if let framing {
                grade.crop = framing.aspect
                grade.customCropRatio = framing.customRatio
                if framing.aspectOnly {
                    grade.cropRectangle = nil
                } else {
                    if !framing.autoFrame {
                        grade.cropRectangle = framing.rectangle
                        grade.geometry = framing.geometry
                    }
                    if !framing.variants.isEmpty {
                        grade.cropVariants = framing.variants
                    }
                }
                grade.stabilisationSolution = nil
            }
            if let auto, resetsAutoAdjustment || auto != grade.autoMode {
                grade.autoMode = auto
                grade.autoAdjustment = nil
            }
            if let autoBias { grade.autoBias = autoBias.value }
            return grade
        }
    }

    private static func validateRetouchSpots(_ spots: [RetouchSpot]) throws {
        guard spots.count <= RetouchSpot.maximumCount, Set(spots.map(\.id)).count == spots.count else {
            throw LuttyError.message("The recipe contains too many or duplicate retouch spots.")
        }
        for spot in spots { try spot.validate() }
    }

    private static func validateText(_ overlays: [TextOverlay]) throws {
        // Match the overlay stack and field limits used by Automation replay.
        guard overlays.count <= 2_048, Set(overlays.map(\.id)).count == overlays.count,
              overlays.allSatisfy({ overlay in
                  overlay.content.utf8.count <= 16_384 && overlay.fontName.utf8.count <= 512 &&
                      (overlay.scaleX.map(TextOverlay.canvasScaleRange.contains) ?? true) &&
                      (overlay.scaleY.map(TextOverlay.canvasScaleRange.contains) ?? true) &&
                      (overlay.start.map { $0.isFinite && $0 >= 0 } ?? true) &&
                      (overlay.end.map { $0.isFinite && $0 > (overlay.start ?? 0) } ?? true)
              }) else {
            throw LuttyError.message("The recipe contains an invalid text overlay.")
        }
    }

    package static func styleFingerprint(of url: URL) throws -> String {
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true, let count = attributes.fileSize, count <= 256 * 1024 * 1024 else {
            throw LuttyError.message("The recipe style is not a supported local file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount: 65_536), !bytes.isEmpty {
            try Task.checkCancellation()
            hash.update(data: bytes)
        }
        return Self.fingerprint(hash.finalize())
    }

    /// The fingerprint of bytes already in memory, in the same form as `styleFingerprint(of:)`.
    static func fingerprint(of data: Data) -> String {
        fingerprint(SHA256.hash(data: data))
    }

    private static func fingerprint(_ digest: SHA256.Digest) -> String {
        "sha256:" + digest.map { String(format: "%02x", $0) }.joined()
    }
}
