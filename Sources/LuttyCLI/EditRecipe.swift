import Foundation
import LuttyCore

struct EditRecipe {
    private let fields: [String: Any]
    private let analyzeFraming: Bool
    private let portable: (changes: Grade, groups: Set<RecipeGroup>)?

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
            let selected = try Self.groups(groups, fallback: recipe.groups).intersection(recipe.groups)
            let library = state.styleURLs
            let creativePaths = state.looks.filter { $0.role != "input" && $0.status != "unsupported" }.map(\.path)
            let prepared = try recipe.prepared(groups: selected, stylePaths: creativePaths) { path in
                try Cube(file: URL(fileURLWithPath: path), library: library)
            }
            analyzeFraming = prepared.runsAutoFrame
            portable = (prepared.applying(to: Grade()), selected)
            self.fields = [:]
        } else {
            guard groups == nil else { throw CLIError.usage("--groups requires a portable edit recipe.") }
            try Self.checkKeys(fields, allowed: ["look", "strength", "picture", "geometry", "styleLayers", "textOverlays", "audio"])
            self.fields = fields
            analyzeFraming = false
            portable = nil
        }
    }

    static func groups(_ value: String?, fallback: Set<RecipeGroup>) throws -> Set<RecipeGroup> {
        guard let value else { return fallback }
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
        return try Set(names.map { name in
            guard let group = RecipeGroup(rawValue: name.trimmingCharacters(in: .whitespaces)) else {
                throw CLIError.usage("Recipe groups are styles, picture, crop, auto, and audio.")
            }
            return group
        })
    }

    func apply(to input: Decision, state: WorkspaceState, file: String) async throws -> Decision {
        if let portable {
            var decision = applyPortable(portable, to: input)
            if analyzeFraming {
                decision.geometry = input.geometry
                decision.rectangle = input.rectangle
                let grade = try decision.grade(library: state.styleURLs)
                let framed = try await GradeEngine().autoFramed(grade, source: URL(fileURLWithPath: file))
                decision.geometry = framed.geometry.isIdentity ? nil : framed.geometry.normalized
                decision.rectangle = framed.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
                return decision
            }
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
            result.picture = try Self.updating(input.picture ?? PictureAdjustments(), with: picture)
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
        if let layers = fields["styleLayers"] {
            guard let layers = layers as? [[String: Any]] else { throw CLIError.usage("Style layers must be an array.") }
            result.styleLayers = try layers.map { layer in
                var value = try Self.updating(StyleLayerDecision(), with: layer, optional: ["styleKey", "texture"])
                if let key = value.styleKey { value.styleKey = try state.creative(key) }
                return value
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
                let value = try Self.updating(defaults, with: properties,
                                              optional: ["background", "start", "end", "scaleX", "scaleY", "presetID"])
                guard (value.scaleX.map(TextOverlay.canvasScaleRange.contains) ?? true),
                      (value.scaleY.map(TextOverlay.canvasScaleRange.contains) ?? true) else {
                    throw CLIError.usage("Text scaleX and scaleY must be between 0.125 and 8.")
                }
                return value
            }
        }
        return result
    }

    private func applyPortable(_ portable: (changes: Grade, groups: Set<RecipeGroup>), to input: Decision) -> Decision {
        var result = input
        let (changes, groups) = portable
        if groups.contains(.styles) {
            result.look = nil
            result.strength = 1
            result.styleLayers = changes.styleLayers
        }
        if groups.contains(.picture) { result.picture = changes.picture }
        if groups.contains(.crop) {
            result.crop = changes.crop == .original
                ? (changes.cropRectangle == nil ? "original" : "free") : changes.crop.rawValue
            result.rectangle = changes.cropRectangle.map { [$0.origin.x, $0.origin.y, $0.width, $0.height] }
            result.customCropRatio = changes.customCropRatio
            result.cropVariants = changes.cropVariants.isEmpty ? nil : changes.cropVariants.mapValues {
                [$0.origin.x, $0.origin.y, $0.width, $0.height]
            }
            result.geometry = changes.geometry.isIdentity ? nil : changes.geometry.normalized
        }
        if groups.contains(.auto) { result.auto = changes.autoMode.rawValue }
        if groups.contains(.audio) { result.audio = changes.audio }
        return result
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
        var edits = try updating(equalized, with: updates, optional: ["loudnessTarget"])
        edits.loudnessTarget = target
        guard edits.isValid else {
            throw CLIError.usage("Audio gain must be between -24 and 12 dB, EQ between -12 and 12 dB, and noise reduction between 0 and 1.")
        }
        return edits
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
