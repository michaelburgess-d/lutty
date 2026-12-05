import Foundation
import LuttyCore

struct EditRecipe {
    private let fields: [String: Any]
    private let portable: PortableEditRecipe.Prepared?

    init(_ encoded: String, groups: String?, state: WorkspaceState) throws {
        let data = Data(encoded.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let fields = object as? [String: Any] else {
            throw CLIError.usage("An edit recipe takes a JSON object.")
        }
        if fields["version"] != nil {
            let recipe: PortableEditRecipe
            do { recipe = try JSONDecoder().decode(PortableEditRecipe.self, from: data) }
            catch { throw CLIError.usage("Invalid portable edit recipe. \(error)") }
            let selected = try Self.groups(groups, fallback: recipe.groups)
            portable = try Self.prepare(recipe, groups: selected, state: state)
            self.fields = [:]
        } else {
            guard groups == nil else { throw CLIError.usage("--groups requires a portable edit recipe.") }
            try Self.checkKeys(fields, allowed: ["look", "strength", "picture", "geometry", "styleLayers", "textOverlays", "audio", "shotMatch"])
            self.fields = fields
            portable = nil
        }
    }

    init(copyingEditsFrom source: Decision, groups: Set<RecipeGroup>, state: WorkspaceState) throws {
        var original = source
        original.inputLut = nil
        if !groups.contains(.styles) {
            original.look = nil
            original.styleLayers = nil
        }
        let grade = try original.grade(library: state.styleURLs)
        let recipe = try PortableEditRecipe(copyingEditsFrom: grade, groups: groups)
        portable = try Self.prepare(recipe, groups: groups, state: state)
        fields = [:]
    }

    private static func prepare(_ recipe: PortableEditRecipe, groups: Set<RecipeGroup>,
                                state: WorkspaceState) throws -> PortableEditRecipe.Prepared {
        let library = state.styleURLs
        let creativePaths = state.looks.filter { $0.role != "input" && $0.status != "unsupported" }.map(\.path)
        return try recipe.prepared(groups: groups, stylePaths: creativePaths) { path in
            try Cube(file: URL(fileURLWithPath: path), library: library)
        }
    }

    func applicableGroups(isVideo: Bool) -> Set<RecipeGroup> {
        portable?.applicableGroups(isVideo: isVideo) ?? []
    }

    static func groups(_ value: String?, fallback: Set<RecipeGroup>) throws -> Set<RecipeGroup> {
        guard let value else { return fallback }
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
        return try Set(names.map { name in
            guard let group = RecipeGroup(rawValue: name.trimmingCharacters(in: .whitespaces)) else {
                throw CLIError.usage("Recipe groups are styles, picture, crop, auto, audio, text, and match.")
            }
            return group
        })
    }

    func apply(to input: Decision, state: WorkspaceState, file: String, isVideo: Bool = true) async throws -> Decision {
        if let portable {
            let groups = portable.applicableGroups(isVideo: isVideo)
            // As the app does: the recipe applies to the target's own grade, which keeps everything outside the
            // recipe's groups, and saved per-aspect crops when the recipe's crop has none.
            var target = input
            if !portable.runsAutoFrame || groups.contains(.styles) {
                // Metadata edits and replacement styles do not read the previous creative LUTs.
                target.look = nil
                target.styleLayers = nil
            }
            if !portable.runsAutoFrame { target.inputLut = nil }
            var grade = try portable.applying(to: target.grade(library: state.styleURLs), isVideo: isVideo)
            if portable.runsAutoFrame {
                grade = try await GradeEngine().autoFramed(grade, source: URL(fileURLWithPath: file))
            }
            let edited = try Decision(edited: grade, source: input)
            var decision = input
            if groups.contains(.styles) {
                decision.look = edited.look
                decision.styleLayers = edited.styleLayers
                decision.strength = edited.strength
            }
            if groups.contains(.crop) {
                decision.crop = grade.crop == .original && grade.cropRectangle != nil ? "free" : edited.crop
                decision.rectangle = edited.rectangle
                decision.customCropRatio = edited.customCropRatio
                if !portable.refitsCrop {
                    decision.cropVariants = edited.cropVariants
                    decision.geometry = edited.geometry
                }
            }
            if groups.contains(.auto) { decision.auto = edited.auto }
            if groups.contains(.picture) { decision.picture = edited.picture }
            if groups.contains(.audio) { decision.audio = edited.audio }
            if groups.contains(.text) { decision.textOverlays = edited.textOverlays }
            if groups.contains(.match) { decision.shotMatch = edited.shotMatch }
            return decision
        }
        var result = input
        if let look = fields["look"] {
            if look is NSNull { result.look = nil }
            else if let name = look as? String { result.look = try state.creative(name) }
            else { throw CLIError.usage("Recipe look must be a style name or null.") }
        }
        if let strength = fields["strength"] {
            guard let number = strength as? Double, (0...1).contains(number) else {
                throw CLIError.usage("Strength must be between 0 and 1.")
            }
            result.strength = number
        }
        if let picture = fields["picture"] {
            result.picture = try Self.updatingPicture(input.picture ?? PictureAdjustments(), with: picture)
        }
        if let geometry = fields["geometry"] {
            if geometry is NSNull {
                result.geometry = nil
            } else {
                let updated = try Self.updating(input.geometry ?? PictureGeometry(), with: geometry,
                                                optional: ["quarterTurns", "flipHorizontal", "flipVertical", "stretch", "vertical",
                                                           "horizontal", "focalLength35", "straighten", "distortion",
                                                           "removeVignetting", "removeFringing", "rawLensCorrection"])
                guard updated.isValid else { throw CLIError.usage("Geometry values are out of range.") }
                result.geometry = updated.isIdentity ? nil : updated.normalized
            }
        }
        if let audio = fields["audio"] {
            result.audio = try Self.updatingAudio(input.audio ?? AudioEdits(), with: audio)
        }
        if let match = fields["shotMatch"] {
            if match is NSNull {
                result.shotMatch = nil
            } else {
                guard match is [String: Any] else {
                    throw CLIError.usage("Recipe shotMatch must be a JSON object or null.")
                }
                do {
                    let encoded = try JSONSerialization.data(withJSONObject: match)
                    result.shotMatch = try ShotMatchAutomation.decodeValidatedLayer(from: encoded)
                } catch {
                    throw CLIError.usage("Invalid shotMatch in recipe: \(error.localizedDescription)")
                }
            }
        }
        if let layers = fields["styleLayers"] {
            guard let layers = layers as? [[String: Any]] else { throw CLIError.usage("Style layers must be an array.") }
            result.styleLayers = try layers.map { layer in
                return try Self.updatingStyleLayer(StyleLayerDecision(), with: layer, state: state)
            }
        }
        if let overlays = fields["textOverlays"] {
            guard let overlays = overlays as? [[String: Any]] else { throw CLIError.usage("Text overlays must be an array.") }
            result.textOverlays = try overlays.map { overlay in
                var properties = overlay
                let preset = properties.removeValue(forKey: "preset")
                let defaults: TextOverlay
                if let preset {
                    guard let name = preset as? String, let selection = TextPreset(rawValue: name) else {
                        throw CLIError.usage("Unknown text preset. Run text presets to list them.")
                    }
                    defaults = selection.overlay()
                } else {
                    let name = properties["kind"] as? String ?? "text"
                    guard let kind = TextOverlay.Kind(rawValue: name) else {
                        throw CLIError.usage("Overlay kind must be title, text, or watermark.")
                    }
                    defaults = TextOverlay(kind: kind)
                }
                return try Self.updatingOverlay(defaults, with: properties)
            }
        }
        return result
    }

    static func updatingPicture(_ settings: PictureAdjustments, with object: Any) throws -> PictureAdjustments {
        try updating(settings, with: object)
    }

    static func updatingStyleLayer(_ layer: StyleLayerDecision, with changes: [String: Any],
                                   state: WorkspaceState) throws -> StyleLayerDecision {
        var value = try updating(layer, with: changes, optional: ["styleKey", "texture", "smartMask"])
        if changes["styleKey"] != nil, let key = value.styleKey { value.styleKey = try state.creative(key) }
        if changes["mask"] != nil, changes["smartMask"] == nil, value.mask != .smart {
            value.smartMask = nil
        }
        do { try SmartMaskEditing.validate(value) }
        catch { throw CLIError.usage(error.localizedDescription) }
        return value
    }

    static func updatingOverlay(_ overlay: TextOverlay, with object: Any) throws -> TextOverlay {
        let value = try updating(overlay, with: object, optional: ["background", "start", "end", "scaleX", "scaleY", "presetID"])
        guard (value.scaleX.map(TextOverlay.canvasScaleRange.contains) ?? true),
              (value.scaleY.map(TextOverlay.canvasScaleRange.contains) ?? true) else {
            throw CLIError.usage("Text scaleX and scaleY must be between 0.125 and 8.")
        }
        return value
    }

    static func updatingAudio(_ defaults: AudioEdits, with object: Any) throws -> AudioEdits {
        if object is NSNull { return AudioEdits() }
        guard var updates = object as? [String: Any] else {
            throw CLIError.usage("Audio settings must be a JSON object.")
        }
        let bands = AudioEdits.EQBand.allCases
        var equalized = defaults
        for band in bands {
            if let value = updates.removeValue(forKey: band.settingsKey) {
                equalized.setEQGain(try eqGain(value), for: band, channel: .both)
            }
        }
        for channel in [AudioEdits.EQChannel.left, .right] {
            let key = channel.rawValue + "EQ"
            guard let value = updates.removeValue(forKey: key) else { continue }
            if value is NSNull {
                for band in bands {
                    equalized.setEQGain(equalized.eqGain(for: band, channel: .both), for: band, channel: channel)
                }
                continue
            }
            guard let values = value as? [String: Any] else {
                throw CLIError.usage("\(key) must be a JSON object or null.")
            }
            try checkKeys(values, allowed: Set(bands.map(\.settingsKey)))
            for band in bands {
                guard let value = values[band.settingsKey] else { continue }
                let gain = value is NSNull ? equalized.eqGain(for: band, channel: .both) : try eqGain(value)
                equalized.setEQGain(gain, for: band, channel: channel)
            }
        }
        // Automatic (or null) follows the export preset; an absent key keeps the current target.
        var target = equalized.loudnessTarget
        if let value = updates.removeValue(forKey: "loudnessTarget") {
            if value is NSNull {
                target = nil
            } else if let setting = (value as? String).flatMap(AudioEdits.LoudnessTargetSetting.init(rawValue:)) {
                target = setting.target
            } else {
                throw CLIError.usage("Loudness target must be automatic, social, podcast or broadcast.")
            }
        }
        var highPassHz = equalized.highPassHz
        if let value = updates.removeValue(forKey: "highPassHz") {
            if value is NSNull {
                highPassHz = nil
            } else {
                highPassHz = try highPassFrequency(value)
            }
        }
        var edits = try updating(equalized, with: updates, optional: ["loudnessTarget", "highPassHz"])
        edits.loudnessTarget = target
        edits.highPassHz = highPassHz
        guard edits.isValid else {
            throw CLIError.usage("Audio gain must be between -24 and 12 dB, EQ between -12 and 12 dB, noise reduction between 0 and 1, and high-pass between 20 and 200 Hz.")
        }
        return edits
    }

    private static func highPassFrequency(_ value: Any) throws -> Double {
        guard !(value is Bool),
              let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              let hz = try? JSONDecoder().decode(Double.self, from: data),
              hz.isFinite,
              AudioEdits.highPassRangeHz.contains(hz) else {
            throw CLIError.usage("High-pass frequency must be between 20 and 200 Hz or null.")
        }
        return hz
    }

    private static func eqGain(_ value: Any) throws -> Double {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        guard let gain = try? JSONDecoder().decode(Double.self, from: data), AudioEdits.eqRange.contains(gain) else {
            throw CLIError.usage("EQ gains must be between -12 and 12 dB.")
        }
        return gain
    }

    private static func updating<Value: Codable>(_ defaults: Value, with object: Any,
                                                 optional: Set<String> = []) throws -> Value {
        guard let updates = object as? [String: Any],
              var base = try json(defaults) as? [String: Any] else {
            throw CLIError.usage("Recipe settings must be JSON objects.")
        }
        try checkKeys(updates, allowed: Set(base.keys).union(optional))
        base.merge(updates) { _, new in new }
        do {
            let encoded = try JSONSerialization.data(withJSONObject: base)
            return try JSONDecoder().decode(Value.self, from: encoded)
        } catch {
            throw CLIError.usage("Invalid recipe settings. \(error)")
        }
    }

    private static func checkKeys(_ object: [String: Any], allowed: Set<String>) throws {
        if let unknown = Set(object.keys).subtracting(allowed).sorted().first {
            throw CLIError.usage("Unknown recipe setting: \(unknown).")
        }
    }
}
