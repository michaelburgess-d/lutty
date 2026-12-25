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
            try Self.checkKeys(fields, allowed: ["look", "strength", "auto", "crop", "picture", "geometry", "stabilisation", "clipMotion", "videoFX", "styleLayers", "textOverlays", "audio", "shotMatch"])
            self.fields = fields
            portable = nil
        }
    }

    init(portable recipe: PortableEditRecipe, groups: String?, state: WorkspaceState) throws {
        let selected = try Self.groups(groups, fallback: recipe.groups)
        portable = try Self.prepare(recipe, groups: selected, state: state)
        self.fields = [:]
    }

    init(copyingEditsFrom source: Decision, groups: Set<RecipeGroup>, state: WorkspaceState) throws {
        var original = source
        if !groups.contains(.source) {
            original.inputLut = nil
        }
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
        let candidatePaths = state.looks
            .filter { $0.status != "unsupported" && ($0.role != "input" || groups.contains(.source)) }
            .map(\.path)
        return try recipe.prepared(groups: groups, stylePaths: candidatePaths) { path in
            try Cube(file: URL(fileURLWithPath: path), library: library)
        }
    }

    func applicableGroups(isVideo: Bool) -> Set<RecipeGroup> {
        portable?.applicableGroups(isVideo: isVideo) ?? []
    }

    func applicableGroups(isVideo: Bool, sourceURL: URL) -> Set<RecipeGroup> {
        portable?.applicableGroups(isVideo: isVideo, sourceURL: sourceURL) ?? []
    }

    static func groups(_ value: String?, fallback: Set<RecipeGroup>) throws -> Set<RecipeGroup> {
        guard let value else { return fallback }
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
        return try Set(names.map { name in
            guard let group = RecipeGroup(rawValue: name.trimmingCharacters(in: .whitespaces)) else {
                throw CLIError.usage("Recipe groups are styles, picture, crop, auto, audio, text, match, retouch, and source.")
            }
            return group
        })
    }

    /// Finds the people in the photos of `files`, a few at once, when the recipe has a crop to place around them.
    func subjects(in files: [String], state: WorkspaceState) -> [String: CropSubjects] {
        guard let crop = fields["crop"] as? String, crop != "original" else { return [:] }
        let photos = files.map { (file: $0, geometry: state.decision($0).geometry ?? PictureGeometry()) }
            .filter { GradeEngine.isStill(URL(fileURLWithPath: $0.file)) }
        let engine = GradeEngine(context: SharedCIContexts.working)
        let found = concurrentMap(photos, width: 4, minimumCount: 2) { photo in
            autoreleasepool { try? engine.cropSubjects(for: URL(fileURLWithPath: photo.file), geometry: photo.geometry) }
        }
        return Dictionary(zip(photos, found).compactMap { photo, subjects in subjects.map { (photo.file, $0) } }, uniquingKeysWith: { $1 })
    }

    func apply(to input: Decision, state: WorkspaceState, file: String, isVideo: Bool = true,
               subjects: CropSubjects? = nil) async throws -> Decision {
        if let portable {
            let sourceURL = URL(fileURLWithPath: file)
            let groups = portable.applicableGroups(isVideo: isVideo, sourceURL: sourceURL)
            // As the app does: the recipe applies to the target's own grade, which keeps everything outside the
            // recipe's groups, and saved per-aspect crops when the recipe's crop has none.
            var target = input
            if !portable.runsAutoFrame || groups.contains(.styles) {
                // Metadata edits and replacement styles do not read the previous creative LUTs.
                target.look = nil
                target.styleLayers = nil
            }
            if !portable.runsAutoFrame { target.inputLut = nil }
            var grade = try portable.applying(to: target.grade(library: state.styleURLs), sourceURL: sourceURL)
            if portable.runsAutoFrame {
                grade = try await GradeEngine(context: SharedCIContexts.working).autoFramed(grade, source: sourceURL)
            }
            let edited = try Decision(edited: grade, source: input)
            var decision = input
            if groups.contains(.source) {
                decision.input = edited.input
                decision.rendering = edited.rendering
                decision.inputLut = edited.inputLut
            }
            if groups.contains(.styles) {
                decision.look = edited.look
                decision.styleLayers = edited.styleLayers
                decision.strength = edited.strength
                if isVideo { decision.videoFX = edited.videoFX }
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
            if groups.contains(.auto) {
                decision.auto = edited.auto
                decision.autoBias = edited.autoBias
            }
            if groups.contains(.picture) {
                decision.picture = edited.picture
                if isVideo {
                    decision.stabilisation = edited.stabilisation
                    decision.clipMotion = edited.clipMotion
                }
            }
            if groups.contains(.audio) { decision.audio = edited.audio }
            if groups.contains(.text) { decision.textOverlays = edited.textOverlays }
            if groups.contains(.match) { decision.shotMatch = edited.shotMatch }
            if groups.contains(.retouch) {
                if isVideo {
                    decision.retouch = edited.retouch
                } else {
                    let filtered = edited.retouch?.filter { !$0.isTimed }
                    decision.retouch = (filtered?.isEmpty == false) ? filtered : nil
                }
                decision.retouchOperations = edited.retouchOperations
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
            var updatedPicture = try Self.updatingPicture(input.picture ?? PictureAdjustments(), with: picture)
            if !isVideo {
                updatedPicture.temporalNoiseReduction = input.picture?.temporalNoiseReduction ?? false
                updatedPicture.motionBlur = input.picture?.motionBlur ?? 0
            }
            result.picture = updatedPicture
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
        if let stabilisation = fields["stabilisation"] {
            if stabilisation is NSNull {
                if isVideo { result.stabilisation = nil }
            } else {
                let updated = try Self.updatingStabilisation(input.stabilisation ?? StabilisationSettings(), with: stabilisation)
                if isVideo {
                    result.stabilisation = updated.isDefault ? nil : updated
                }
            }
        }
        if let clipMotion = fields["clipMotion"] {
            if clipMotion is NSNull {
                if isVideo { result.clipMotion = nil }
            } else {
                guard clipMotion is [String: Any] else {
                    throw CLIError.usage("Recipe clipMotion must be a JSON object or null.")
                }
                do {
                    let encoded = try JSONSerialization.data(withJSONObject: clipMotion)
                    let decoded = try JSONDecoder().decode(ClipMotion.self, from: encoded)
                    if isVideo {
                        result.clipMotion = (decoded.isNeutral && decoded.autoEdgeClamp) ? nil : decoded
                    }
                } catch {
                    throw CLIError.usage("Invalid clipMotion in recipe: \(error.localizedDescription)")
                }
            }
        }
        if let videoFX = fields["videoFX"] {
            if videoFX is NSNull {
                if isVideo { result.videoFX = nil }
            } else {
                guard videoFX is [[String: Any]] else {
                    throw CLIError.usage("Recipe videoFX must be an array or null.")
                }
                do {
                    let encoded = try JSONSerialization.data(withJSONObject: videoFX)
                    let decoded = try JSONDecoder().decode([VideoFXSpan].self, from: encoded)
                    if isVideo {
                        result.videoFX = decoded.isEmpty ? nil : decoded
                    }
                } catch {
                    throw CLIError.usage("Invalid videoFX in recipe: \(error.localizedDescription)")
                }
            }
        }
        if let auto = fields["auto"] {
            let mode: AutoMode? = switch auto {
            case let isOn as NSNumber where CFGetTypeID(isOn) == CFBooleanGetTypeID(): isOn.boolValue ? .auto : .off
            case let name as String: AutoMode(rawValue: name)
            default: nil
            }
            guard let mode else { throw CLIError.usage("Recipe auto must be true, false, auto, color, tone, off or default.") }
            result.auto = mode.rawValue
        }
        if let crop = fields["crop"] {
            guard let name = crop as? String else { throw CLIError.usage("Recipe crop must be original or a shape such as 4:5.") }
            result.rectangle = nil
            result.customCropRatio = nil
            if name == "original" {
                result.crop = name
            } else {
                if let shape = FrameCrop(rawValue: name), shape.ratio != nil {
                    result.crop = shape.rawValue
                } else if let ratio = FrameCrop.parseRatio(name) {
                    result.crop = FrameCrop.custom.rawValue
                    result.customCropRatio = ratio
                } else {
                    throw CLIError.usage("Recipe crop must be original or a shape such as 4:5.")
                }
                // Each file gets its own place for the crop, so that people stay in it, as Style & Send does.
                let source = URL(fileURLWithPath: file), grade = try result.grade(library: state.styleURLs)
                let engine = GradeEngine(context: SharedCIContexts.working)
                let area: CGRect?
                if isVideo {
                    area = try await engine.autoFramed(grade, source: source, mode: .shape).cropRectangle
                } else {
                    // The recipe itself may have turned the picture.
                    let known = subjects.flatMap { $0.geometry == grade.geometry.normalized ? $0 : nil }
                    area = FinishEdit.area(of: grade, subjects: try known ?? engine.cropSubjects(for: source, geometry: grade.geometry))
                }
                result.rectangle = area.map { [$0.minX, $0.minY, $0.width, $0.height] }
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

    static func updatingStabilisation(_ defaults: StabilisationSettings, with object: Any) throws -> StabilisationSettings {
        if object is NSNull { return StabilisationSettings() }
        let updated = try updating(
            defaults,
            with: object,
            optional: ["enabled", "mode", "strength", "maxZoom", "framing", "rollingShutter", "tripodReferenceSourceTime"]
        )
        guard updated.isValid else {
            throw CLIError.usage("Stabilisation values are out of range (strength 0...1; maxZoom 1.05...1.50; tripodReferenceSourceTime >= 0).")
        }
        return updated
    }

    /// Returns a human-readable warning when a recipe sets video-only frame FX on a still photo.
    func videoOnlyFrameFXWarning(isVideo: Bool) -> String? {
        guard !isVideo else { return nil }
        if let picture = fields["picture"] as? [String: Any] {
            let hasTemporal = (picture["temporalNoiseReduction"] as? Bool) == true
            let hasBlur = (picture["motionBlur"] as? Double).map { $0 > 0 } ?? false
            if hasTemporal || hasBlur {
                return "Video frame effects (temporalNoiseReduction, motionBlur) apply to video only and were ignored on this still photo."
            }
        }
        return nil
    }

    static func updatingPicture(_ settings: PictureAdjustments, with object: Any) throws -> PictureAdjustments {
        if object is NSNull { return PictureAdjustments() }
        guard var updates = object as? [String: Any] else {
            throw CLIError.usage("Picture settings must be a JSON object.")
        }
        if let rawTemporal = updates["temporalNoiseReduction"] {
            guard let num = rawTemporal as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
                throw CLIError.usage("temporalNoiseReduction must be a boolean.")
            }
        }
        if let rawBlur = updates["motionBlur"] {
            guard !(rawBlur is Bool),
                  let num = rawBlur as? NSNumber,
                  CFGetTypeID(num) != CFBooleanGetTypeID(),
                  num.doubleValue.isFinite,
                  (0...1).contains(num.doubleValue) else {
                throw CLIError.usage("motionBlur must be a number between 0 and 1.")
            }
        }
        var rgb = settings.rgb
        if let rawRGB = updates.removeValue(forKey: "rgb") {
            rgb = try updatingTonalRGB(rgb, with: rawRGB)
        }
        var colours = settings.colours
        if let rawColours = updates.removeValue(forKey: "colours") {
            colours = try updatingSelectiveColours(with: rawColours)
        }
        var curve = settings.curve
        if let rawCurve = updates.removeValue(forKey: "curve") {
            curve = try updatingBrightnessCurve(with: rawCurve)
        }
        var depth = settings.depth
        if let rawDepth = updates.removeValue(forKey: "depth") {
            depth = try updatingDepth(depth ?? DepthAdjustments(), with: rawDepth)
        }
        var base = settings
        base.rgb = TonalRGBAdjustments()
        base.colours = []
        base.curve = nil
        base.depth = nil
        base.autoTweaks = AutoBiasSliderRecord()
        var result = try updating(base, with: updates, optional: ["temporalNoiseReduction", "motionBlur"])
        result.rgb = rgb
        result.colours = colours
        result.curve = curve
        result.depth = depth?.normalized()
        result.autoTweaks = settings.autoTweaks
        guard result.hasValidBounds else {
            throw CLIError.usage("Picture adjustments are out of range (exposure -4...4; tone/color/RGB/selective amounts -1...1; detail/vignette/depth 0...1; haze tint -1...1).")
        }
        return result
    }

    private static func updatingSelectiveColours(with object: Any) throws -> [ColourChange] {
        if object is NSNull { return [] }
        guard let list = object as? [[String: Any]] else {
            throw CLIError.usage("Picture colours must be a JSON array or null.")
        }
        guard list.count <= ColourChange.maxCount else {
            throw CLIError.usage("At most \(ColourChange.maxCount) selective colours are supported.")
        }
        do {
            let encoded = try JSONSerialization.data(withJSONObject: list)
            let decoded = try JSONDecoder().decode([ColourChange].self, from: encoded)
            guard decoded.allSatisfy(\.hasValidBounds) else {
                throw CLIError.usage("Selective colour values are out of range.")
            }
            return decoded.map { $0.normalized() }
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.usage("Invalid selective colours in picture settings.")
        }
    }

    private static func updatingBrightnessCurve(with object: Any) throws -> BrightnessCurve? {
        if object is NSNull { return nil }
        guard object is [String: Any] else {
            throw CLIError.usage("Picture curve must be a JSON object or null.")
        }
        do {
            let encoded = try JSONSerialization.data(withJSONObject: object)
            let decoded = try JSONDecoder().decode(BrightnessCurve.self, from: encoded)
            guard decoded.hasValidBounds else {
                throw CLIError.usage("Brightness curve needs 2 to 8 ordered points in 0...1.")
            }
            return decoded.normalized()
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.usage("Invalid brightness curve in picture settings.")
        }
    }

    private static func updatingDepth(_ current: DepthAdjustments, with object: Any) throws -> DepthAdjustments? {
        if object is NSNull { return nil }
        guard let map = object as? [String: Any] else {
            throw CLIError.usage("Picture depth settings must be a JSON object or null.")
        }
        try checkKeys(map, allowed: ["blur", "haze"])
        var updated = current
        if let rawBlur = map["blur"] {
            if rawBlur is NSNull {
                updated.blur = LensBlurSettings()
            } else if var blurMap = rawBlur as? [String: Any] {
                if let ap = blurMap["aperture"] as? String, let parsed = ApertureShape(cliName: ap) {
                    blurMap["aperture"] = parsed.rawValue
                }
                if let fm = blurMap["focusMode"] as? String, let parsed = DepthFocusMode(cliName: fm) {
                    blurMap["focusMode"] = parsed.rawValue
                }
                updated.blur = try updating(updated.blur, with: blurMap, optional: ["focusPoint", "keyframes"])
            } else {
                throw CLIError.usage("Depth blur settings must be a JSON object or null.")
            }
        }
        if let rawHaze = map["haze"] {
            if rawHaze is NSNull {
                updated.haze = AtmosphericHazeSettings()
            } else if let hazeMap = rawHaze as? [String: Any] {
                updated.haze = try updating(updated.haze, with: hazeMap)
            } else {
                throw CLIError.usage("Depth haze settings must be a JSON object or null.")
            }
        }
        guard updated.hasValidBounds else {
            throw CLIError.usage("Depth adjustments are out of range (blur/haze amounts 0...1; haze tint -1...1).")
        }
        return updated.normalized()
    }

    private static func updatingTonalRGB(_ current: TonalRGBAdjustments, with object: Any) throws -> TonalRGBAdjustments {
        if object is NSNull { return TonalRGBAdjustments() }
        guard let ranges = object as? [String: Any] else {
            throw CLIError.usage("Tonal RGB settings must be a JSON object or null.")
        }
        try checkKeys(ranges, allowed: Set(TonalRGBRange.allCases.map(\.rawValue)))
        var updated = current
        for (rangeKey, rawRangeValue) in ranges {
            guard let range = TonalRGBRange(rawValue: rangeKey) else { continue }
            if rawRangeValue is NSNull {
                updated.reset(range)
                continue
            }
            guard let channels = rawRangeValue as? [String: Any] else {
                throw CLIError.usage("Tonal RGB range \(rangeKey) must be a JSON object or null.")
            }
            try checkKeys(channels, allowed: Set(TonalRGBChannel.allCases.map(\.rawValue)))
            for (channelKey, rawChannelValue) in channels {
                guard let channel = TonalRGBChannel(rawValue: channelKey) else { continue }
                let value = try tonalRGBValue(rawChannelValue, label: "\(rangeKey).\(channelKey)")
                updated[range, channel] = value
            }
        }
        return updated
    }

    private static func tonalRGBValue(_ value: Any, label: String) throws -> Double {
        guard !(value is Bool),
              let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
              let decoded = try? JSONDecoder().decode(Double.self, from: data),
              decoded.isFinite, (-1...1).contains(decoded) else {
            throw CLIError.usage("Tonal RGB \(label) must be between -1 and 1.")
        }
        return decoded
    }

    static func updatingStyleLayer(_ layer: StyleLayerDecision, with changes: [String: Any],
                                   state: WorkspaceState) throws -> StyleLayerDecision {
        var mutableChanges = changes
        var hasAdjustmentsUpdate = false
        var updatedAdjustments = layer.adjustments
        if let rawAdjustments = mutableChanges.removeValue(forKey: "adjustments") {
            hasAdjustmentsUpdate = true
            if rawAdjustments is NSNull {
                updatedAdjustments = nil
            } else {
                let merged = try updatingPicture(layer.adjustments ?? PictureAdjustments(), with: rawAdjustments)
                guard merged.vignette == 0 else {
                    throw CLIError.usage("Vignette applies to the whole cropped frame and cannot be set on an adjustment layer.")
                }
                guard !merged.hasDepthEffects else {
                    throw CLIError.usage("Depth effects apply to the whole frame and cannot be set on an adjustment layer.")
                }
                updatedAdjustments = merged
            }
        }
        var value = try updating(layer, with: mutableChanges, optional: ["styleKey", "texture", "smartMask", "adjustments"])
        if hasAdjustmentsUpdate {
            value.adjustments = updatedAdjustments
        }
        if changes["styleKey"] != nil, let key = value.styleKey { value.styleKey = try state.creative(key) }
        if changes["mask"] != nil, changes["smartMask"] == nil, value.mask != .smart {
            value.smartMask = nil
        }
        do {
            try SmartMaskEditing.validate(value)
            try value.validateAdjustmentLayer()
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
        return value
    }

    static func updatingOverlay(_ overlay: TextOverlay, with object: Any) throws -> TextOverlay {
        let value = try updating(
            overlay,
            with: object,
            optional: [
                "background", "start", "end", "scaleX", "scaleY", "presetID",
                "backingStyle", "backingColor", "backingOpacity", "accentColor",
                "strokeColor", "strokeWidth", "shadowOpacity",
                "enterAnimation", "exitAnimation", "enterDuration", "exitDuration",
            ]
        )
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
        var eqPresetID = equalized.eqPresetID
        if let value = updates.removeValue(forKey: "eqPresetID") {
            if value is NSNull {
                eqPresetID = nil
            } else if let raw = value as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    eqPresetID = nil
                } else if let preset = AudioEQPreset.parse(trimmed) {
                    eqPresetID = preset == .flat ? nil : preset.rawValue
                } else {
                    throw CLIError.usage("Unknown EQ preset '\(raw)'. Run audio presets to list them.")
                }
            } else {
                throw CLIError.usage("eqPresetID must be an EQ preset identifier or null.")
            }
        }
        var edits = try updating(equalized, with: updates, optional: ["loudnessTarget", "highPassHz", "eqPresetID"])
        edits.loudnessTarget = target
        edits.highPassHz = highPassHz
        edits.eqPresetID = eqPresetID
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

enum RecipeLibraryCommands {
    static func run(_ command: Invocation, store: RecipeLibraryStore = .shared) throws -> Any {
        switch command.command.id {
        case "recipe list":
            let entries = store.list()
            return [
                "recipes": entries.map(describe),
                "count": entries.count,
            ]
        case "recipe show":
            let ref = command.arguments[0]
            guard let entry = store.find(nameOrID: ref) else {
                throw CLIError.failed("E_OPERATION", "No saved recipe matches “\(ref)”.")
            }
            return [
                "saved": describe(entry),
                "recipe": try json(entry.recipe),
            ]
        case "recipe rename":
            let ref = command.arguments[0]
            let newName = command.arguments[1]
            guard let entry = store.find(nameOrID: ref) else {
                throw CLIError.failed("E_OPERATION", "No saved recipe matches “\(ref)”.")
            }
            let updated: SavedEditRecipe
            do {
                updated = try store.rename(id: entry.id, to: newName)
            } catch let error as LuttyError {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            return [
                "saved": describe(updated),
                "recipe": try json(updated.recipe),
            ]
        case "recipe remove":
            let ref = command.arguments[0]
            guard let entry = store.find(nameOrID: ref) else {
                throw CLIError.failed("E_OPERATION", "No saved recipe matches “\(ref)”.")
            }
            do {
                try store.remove(id: entry.id)
            } catch let error as LuttyError {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            return [
                "removed": describe(entry),
            ]
        default:
            throw CLIError.usage("Choose recipe list, save, show, rename, or remove.")
        }
    }

    static func describe(_ entry: SavedEditRecipe) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        return [
            "id": entry.id.uuidString,
            "name": entry.name,
            "version": entry.recipe.version,
            "groups": RecipeGroup.allCases.filter(entry.recipe.groups.contains).map(\.rawValue),
            "createdAt": formatter.string(from: entry.createdAt),
            "updatedAt": formatter.string(from: entry.updatedAt),
        ]
    }
}
