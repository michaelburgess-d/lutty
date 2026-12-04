import Foundation

public struct AutomationWorkflow: Codable, Identifiable, Sendable {
    public static let fileSizeLimit = 8 * 1024 * 1024
    public static let stepLimit = 1_000
    /// The newest workflow format this build reads. Version 2 adds `unify` steps. Version 3 adds the content records
    /// of LUTs that darktable and RawTherapee presets reference. Version 1 files are unchanged.
    public static let currentVersion = 3

    public let id: UUID
    /// The oldest format that holds this workflow: 1 without Unify steps or preset LUT records, so older builds still
    /// read it, 2 with Unify steps, and 3 when a step records the LUTs a preset baked in.
    public var version: Int { steps.contains(where: \.recordsLUTs) ? 3 : (unify.isEmpty ? 1 : 2) }
    /// The version the file declared. A newer one is refused by `validate()`.
    private let declaredVersion: Int
    /// True when a file declared a version before 3 yet holds preset LUT records. Steps recorded later, into a
    /// workflow loaded from an older file, raise the version written instead.
    private let mislabelledLUTRecords: Bool
    public var name: String
    /// Edits replayed on each file's grade.
    public var steps: [AutomationStep]
    /// Changes replayed on a Unify reel, after the grade steps (see AutomationUnify.swift).
    public var unify: [AutomationUnifyStep]

    public init(id: UUID = UUID(), name: String, steps: [AutomationStep] = [], unify: [AutomationUnifyStep] = []) {
        self.id = id
        self.declaredVersion = Self.currentVersion
        self.mislabelledLUTRecords = false
        self.name = name
        self.steps = steps
        self.unify = unify
    }

    private enum CodingKeys: String, CodingKey {
        case id, version, name, steps, unify
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        declaredVersion = try container.decode(Int.self, forKey: .version)
        name = try container.decode(String.self, forKey: .name)
        // A newer format is reported by validate() rather than as a decoding failure.
        guard (1...Self.currentVersion).contains(declaredVersion) else {
            steps = []
            unify = []
            mislabelledLUTRecords = false
            return
        }
        steps = try container.decode([AutomationStep].self, forKey: .steps)
        unify = try container.decodeIfPresent([AutomationUnifyStep].self, forKey: .unify) ?? []
        mislabelledLUTRecords = declaredVersion < 3 && steps.contains(where: \.recordsLUTs)
    }

    /// Version 1 workflows encode exactly as before: `id`, `version`, `name` and `steps`.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(version, forKey: .version)
        try container.encode(name, forKey: .name)
        try container.encode(steps, forKey: .steps)
        if !unify.isEmpty { try container.encode(unify, forKey: .unify) }
    }

    public var requiresVideo: Bool { steps.contains(where: \.requiresVideo) }
    public var requiresSourceDuration: Bool { steps.contains(where: \.requiresSourceDuration) }

    public func validate() throws {
        guard (1...Self.currentVersion).contains(declaredVersion) else {
            throw LuttyError.message("This workflow needs a newer version of Lutty.")
        }
        guard declaredVersion >= 2 || unify.isEmpty else {
            throw LuttyError.message("Unify steps need a version 2 workflow.")
        }
        guard !mislabelledLUTRecords else {
            throw LuttyError.message("Preset LUT records need a version 3 workflow.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 512 else {
            throw LuttyError.message("Give the workflow a name of up to 512 bytes.")
        }
        let count = steps.count + unify.count
        guard (1...Self.stepLimit).contains(count), Set(steps.map(\.id) + unify.map(\.id)).count == count else {
            throw LuttyError.message("A workflow needs one to \(Self.stepLimit) steps with distinct identifiers.")
        }
        for step in steps {
            try Task.checkCancellation()
            try step.validate()
        }
        _ = try recordedLUTs()
        for step in unify {
            try Task.checkCancellation()
            try step.validate()
        }
    }

    public static func load(from url: URL) throws -> Self {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a local workflow file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: fileSizeLimit + 1) ?? Data()
        guard data.count <= fileSizeLimit else { throw LuttyError.message("The workflow exceeds the 8 MiB limit.") }
        let workflow: Self
        do { workflow = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw LuttyError.message("The file is not a valid Lutty workflow.") }
        try workflow.validate()
        return workflow
    }

    public func prepared(availableStyles: [String: Cube]) throws -> Prepared {
        try prepared(stylePaths: Array(availableStyles.keys)) { availableStyles[$0] }
    }

    public func prepared(stylePaths: [String], loadStyle: (String) throws -> Cube?) throws -> Prepared {
        try validate()
        let required = Set(steps.flatMap { $0.styleDependencies })
        let recorded = try recordedLUTs()
        var resolved: [String: ResolvedAutomationStyle] = [:]
        var differing: Set<String> = []
        if !required.isEmpty {
            for path in Set(stylePaths).sorted() {
                try Task.checkCancellation()
                let url = URL(fileURLWithPath: path)
                guard let key = try? PortableEditRecipe.styleFingerprint(of: url),
                      required.contains(key), resolved[key] == nil, let style = try loadStyle(path) else { continue }
                // The same preset file renders differently when the library's LUTs it names differ. Workflows
                // recorded before version 3 hold no such record and match on the preset file alone.
                if let expected = recorded[key], style.lutDependencies != expected {
                    differing.insert(key)
                    continue
                }
                resolved[key] = ResolvedAutomationStyle(path: url.path, cube: style)
                if resolved.count == required.count { break }
            }
            let missing = required.subtracting(resolved.keys)
            func titles(_ keys: Set<String>) -> String {
                Set(steps.flatMap { step in keys.compactMap { step.dependencyNames[$0] } }).sorted()
                    .joined(separator: ", ")
            }
            let changed = missing.intersection(differing)
            if !changed.isEmpty {
                throw LuttyError.message("The library's LUTs for the workflow styles differ from those it was " +
                                         "recorded with: \(titles(changed)).")
            }
            if !missing.isEmpty {
                throw LuttyError.message("Import the missing workflow styles: \(titles(missing)).")
            }
        }
        return Prepared(steps: steps, styles: resolved)
    }

    /// The LUT content each recorded preset baked in, by preset fingerprint, across all steps.
    private func recordedLUTs() throws -> [String: [String: String]] {
        var recorded: [String: [String: String]] = [:]
        for step in steps {
            for (key, luts) in step.lutDependencies ?? [:] {
                if let earlier = recorded[key], earlier != luts {
                    throw LuttyError.message("The workflow records different LUTs for the same style.")
                }
                recorded[key] = luts
            }
        }
        return recorded
    }

    public struct Prepared: Sendable {
        fileprivate let steps: [AutomationStep]
        fileprivate let styles: [String: ResolvedAutomationStyle]

        public func apply(to original: Grade, source: URL, sourceDuration: Double? = nil) async throws -> Grade {
            var grade = original
            for step in steps {
                try Task.checkCancellation()
                try step.apply(to: &grade, styles: styles, isVideo: GradeEngine.isVideo(source), sourceDuration: sourceDuration)
                if let request = step.autoFrameRequest, let mode = AutoFrameMode(rawValue: request.mode) {
                    grade = try await GradeEngine().autoFramed(grade, source: source, mode: mode)
                }
                if let request = step.styleAutoRequest {
                    let estimate = try await GradeEngine().estimateStyleControls(source: source, grade: grade,
                                                                                 method: request.method)
                    grade.picture = estimate.applying(to: grade.picture, controls: request.controls)
                }
            }
            return grade
        }

        public func apply(to original: Grade, isVideo: Bool, sourceDuration: Double? = nil) throws -> Grade {
            var grade = original
            for (index, step) in steps.enumerated() {
                try Task.checkCancellation()
                do {
                    guard step.autoFrameRequest == nil else {
                        throw LuttyError.message("Auto Frame requires source media.")
                    }
                    guard step.styleAutoRequest == nil else {
                        throw LuttyError.message("Auto Style Controls requires source media.")
                    }
                    try step.apply(to: &grade, styles: styles, isVideo: isVideo, sourceDuration: sourceDuration)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw LuttyError.message("Step \(index + 1) (\(step.title)): \(error.localizedDescription)")
                }
            }
            return grade
        }
    }
}

public struct AutomationStep: Codable, Identifiable, Sendable {
    public let id: UUID
    public var title: String

    private let picture: [String: Double]?
    private let crop: CropChange?
    private let auto: AutoMode?
    private let input: String?
    private let rendering: LogRendering?
    private let technical: StyleChange?
    private let look: StyleChange?
    private let strength: Double?
    private let styles: AutomationStackChange<StyleLayerDecision>?
    private let text: AutomationStackChange<TextOverlay>?
    private let timeline: TimelineEdits.AutomationChange?
    private let audio: AudioEdits.Change?
    /// Estimates Style Controls again on each target, instead of copying the recorded numbers.
    private let styleAuto: StyleAutoRequest?
    fileprivate let dependencyNames: [String: String]
    /// For a recorded preset fingerprint, the LUTs the preset names, with the fingerprint of the content it baked in
    /// or `Cube.unavailableLUT` (version 3). Absent in steps recorded by earlier builds.
    fileprivate let lutDependencies: [String: [String: String]]?

    fileprivate var recordsLUTs: Bool { lutDependencies != nil }

    private struct StyleAutoRequest: Codable, Sendable {
        let method: StyleAutoMethod
        let controls: [StyleAutoControl]
    }

    public var styleAutoRequest: (method: StyleAutoMethod, controls: Set<StyleAutoControl>)? {
        styleAuto.map { (method: $0.method, controls: Set($0.controls)) }
    }

    /// A step that runs Auto Style Controls on each target with the given method and controls.
    public static func autoStyleControlsStep(id: UUID = UUID(), title: String = "Auto Style Controls",
                                             method: StyleAutoMethod = .standard,
                                             controls: Set<StyleAutoControl> = StyleAutoControl.all) throws -> Self {
        let request = StyleAutoRequest(method: method,
                                       controls: StyleAutoControl.allCases.filter(controls.contains))
        let step = try Self(id: id, before: Grade(), after: Grade(), title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: nil, styleAuto: request)
        try step.validate()
        return step
    }

    private struct CropChange: Codable, Sendable {
        let aspect: String
        let rectangle: CGRect?
        var customRatio: Double?
        var variants: [String: CGRect]?
        /// Present only when the step changed rotation, mirroring, perspective or stretch.
        var geometry: PictureGeometry?
        /// When set, re-runs Auto Frame with this mode (`auto`, `level`, `frame`, `compose`) instead of freezing numbers.
        var autoFrameMode: String?
    }

    public var autoFrameRequest: (mode: String, aspect: FrameCrop, customRatio: Double?)? {
        guard let crop, let mode = crop.autoFrameMode, let aspect = FrameCrop(rawValue: crop.aspect) else { return nil }
        return (mode, aspect, crop.customRatio)
    }

    private enum StyleChange: Codable, Sendable {
        case clear
        case use(String)

        var key: String? {
            if case let .use(key) = self { return key }
            return nil
        }
    }

    public var requiresVideo: Bool {
        timeline != nil || audio != nil || input.flatMap(InputProfile.init(rawValue:))?.isLog == true ||
            text?.upserts.contains { $0.start != nil || $0.end != nil } == true
    }

    public var requiresSourceDuration: Bool { timeline?.requiresSourceDuration == true }

    public static func capture(id: UUID = UUID(), before: Grade, after: Grade, title: String,
                               availableStyles: [String: Cube] = [:], resetCuts: Bool = false) throws -> Self? {
        let step = try Self(id: id, before: before, after: after, title: title, availableStyles: availableStyles,
                            resetCuts: resetCuts, autoFrameMode: nil)
        guard !step.isEmpty else { return nil }
        try step.validate()
        return step
    }

    public static func autoFrameStep(id: UUID = UUID(), title: String = "Auto Frame",
                                     aspect: FrameCrop = .original, customRatio: Double? = nil,
                                     mode: String = "auto") throws -> Self {
        var after = Grade()
        after.crop = aspect
        after.customCropRatio = customRatio
        let step = try Self(id: id, before: Grade(), after: after, title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: mode)
        try step.validate()
        return step
    }

    private init(id: UUID, before: Grade, after: Grade, title: String, availableStyles: [String: Cube],
                 resetCuts: Bool, autoFrameMode: String?, styleAuto: StyleAutoRequest? = nil) throws {
        self.id = id
        self.title = title
        self.styleAuto = styleAuto
        let changedPicture = Self.pictureFields.compactMap { field -> (String, Double)? in
            let value = after.picture[keyPath: field.keyPath]
            return before.picture[keyPath: field.keyPath] == value ? nil : (field.name, value)
        }
        picture = changedPicture.isEmpty ? nil : Dictionary(uniqueKeysWithValues: changedPicture)
        let reframed = before.geometry.normalized != after.geometry.normalized
        let variantsChanged = before.cropVariants != after.cropVariants
        if let autoFrameMode {
            crop = CropChange(aspect: after.crop.rawValue, rectangle: nil,
                              customRatio: after.crop == .custom ? after.effectiveCropRatio : nil,
                              variants: nil, geometry: nil, autoFrameMode: autoFrameMode)
        } else {
            crop = before.crop == after.crop && before.cropRectangle == after.cropRectangle &&
                before.customCropRatio == after.customCropRatio && !reframed && !variantsChanged ? nil
                : CropChange(aspect: after.crop.rawValue, rectangle: after.cropRectangle,
                             customRatio: after.crop == .custom ? after.effectiveCropRatio : nil,
                             variants: variantsChanged ? after.cropVariants : nil,
                             geometry: reframed ? after.geometry.normalized : nil, autoFrameMode: nil)
        }
        auto = before.autoMode == after.autoMode ? nil : after.autoMode
        input = before.input == after.input ? nil : after.input.rawValue
        rendering = before.rendering == after.rendering ? nil : after.rendering
        text = try .capture(before: before.textOverlays, after: after.textOverlays, fields: Self.textFields)
        timeline = after.timeline.automationChange(from: before.timeline, resetCuts: resetCuts)
        audio = .init(before: before.audio, after: after.audio)

        let library = availableStyles.merging(after.layerStyles) { _, current in current }
        var keys: [String: String] = [:]
        var dependencies: [String: String] = [:]
        var luts: [String: [String: String]] = [:]
        func portable(_ key: String, name: String, style: Cube?) throws -> String {
            if StockLook(rawValue: key) != nil { return key }
            if let saved = keys[key] { return saved }
            let url = URL(fileURLWithPath: key)
            let fingerprint = try PortableEditRecipe.styleFingerprint(of: url)
            // A style kept only as an unresolved reference has no loaded content to record; its step matches on
            // the style file alone, as steps recorded before version 3 do.
            if let style, !style.lutDependencies.isEmpty { luts[fingerprint] = style.lutDependencies }
            keys[key] = fingerprint
            dependencies[fingerprint] = name
            return fingerprint
        }
        func styleChange(_ cube: Cube?, unresolved: String?) throws -> StyleChange {
            if let unresolved {
                return try .use(portable(unresolved, name: URL(fileURLWithPath: unresolved).lastPathComponent,
                                         style: nil))
            }
            guard let cube else { return .clear }
            if let stock = cube.stockLook { return .use(stock.rawValue) }
            guard let path = library.first(where: { $0.value.id == cube.id })?.key else {
                throw LuttyError.message("Import \(cube.title) before recording it.")
            }
            return try .use(portable(path, name: cube.title, style: cube))
        }
        let technicalChanged = before.technicalLook?.id != after.technicalLook?.id ||
            before.unresolvedTechnicalStyle != after.unresolvedTechnicalStyle
        technical = technicalChanged ? try styleChange(after.technicalLook, unresolved: after.unresolvedTechnicalStyle) : nil
        let lookChanged = before.look?.id != after.look?.id || before.unresolvedCreativeStyle != after.unresolvedCreativeStyle
        look = lookChanged ? try styleChange(after.look, unresolved: after.unresolvedCreativeStyle) : nil
        let hasLook = after.look != nil || after.unresolvedCreativeStyle != nil
        strength = (hasLook && (lookChanged || after.strength != before.strength)) ? after.strength : nil
        if var layers = try AutomationStackChange.capture(before: before.styleLayers, after: after.styleLayers,
                                                          fields: Self.styleFields) {
            for index in layers.upserts.indices {
                if let key = layers.upserts[index].styleKey {
                    layers.upserts[index].styleKey = try portable(key, name: layers.upserts[index].name,
                                                                  style: library[key])
                }
            }
            styles = layers
        } else {
            styles = nil
        }
        dependencyNames = dependencies
        lutDependencies = luts.isEmpty ? nil : luts
    }

    fileprivate var styleDependencies: [String] {
        ([technical?.key, look?.key] + (styles?.upserts.map(\.styleKey) ?? []))
            .compactMap { $0 }.filter { StockLook(rawValue: $0) == nil }
    }

    private var isEmpty: Bool {
        picture == nil && crop == nil && auto == nil && input == nil && rendering == nil && technical == nil &&
            look == nil && strength == nil && styles == nil && text == nil && timeline == nil && audio == nil &&
            styleAuto == nil
    }

    fileprivate func validate() throws {
        guard !isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512,
              Set(dependencyNames.keys) == Set(styleDependencies),
              dependencyNames.values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }),
              styleDependencies.allSatisfy(Self.validFingerprint),
              (lutDependencies ?? [:]).allSatisfy({ key, luts in
                  dependencyNames[key] != nil && !luts.isEmpty && luts.count <= 64 && luts.allSatisfy { reference, value in
                      reference.utf8.count <= 4_096 && (value == Cube.unavailableLUT || Self.validFingerprint(value))
                  }
              }),
              input.map({ InputProfile(rawValue: $0) != nil }) ?? true,
              strength.map({ (0...1).contains($0) }) ?? true else {
            throw LuttyError.message("The workflow contains an invalid edit step.")
        }
        if let crop, FrameCrop(rawValue: crop.aspect) == nil || !(crop.rectangle.map(CropGeometry.isValid) ?? true) ||
            !(crop.customRatio.map { $0.isFinite && FrameCrop.customRatioRange.contains($0) } ?? true) ||
            !(crop.variants?.values.allSatisfy(CropGeometry.isValid) ?? true) ||
            !(crop.autoFrameMode.map { ["auto", "level", "frame", "compose"].contains($0) } ?? true) ||
            !(crop.geometry?.isValid ?? true) {
            throw LuttyError.message("The workflow contains an invalid crop.")
        }
        if let styleAuto, styleAuto.controls.isEmpty || Set(styleAuto.controls).count != styleAuto.controls.count {
            throw LuttyError.message("The workflow contains an invalid Auto Style Controls step.")
        }
        if let picture {
            let valid = picture.allSatisfy { key, value in
                Self.pictureFields.first(where: { $0.name == key })?.range.contains(value) == true
            }
            guard valid, !picture.isEmpty else { throw LuttyError.message("The workflow contains invalid Picture values.") }
        }
        if let styles {
            try styles.validate(fields: Self.styleFields)
            guard styles.upserts.allSatisfy({ (0...1).contains($0.strength) }) else {
                throw LuttyError.message("The workflow contains an invalid style strength.")
            }
        }
        if let text {
            try text.validate(fields: Self.textFields)
            guard text.upserts.allSatisfy(Self.validOverlay) else {
                throw LuttyError.message("The workflow contains an invalid text overlay.")
            }
        }
        if let audio {
            var edits = AudioEdits()
            audio.apply(to: &edits)
            guard !audio.isEmpty, edits.isValid else {
                throw LuttyError.message("The workflow contains invalid audio adjustments.")
            }
        }
        try timeline?.validate()
    }

    fileprivate func apply(to grade: inout Grade, styles resolved: [String: ResolvedAutomationStyle],
                           isVideo: Bool, sourceDuration: Double?) throws {
        guard isVideo || !requiresVideo else { throw LuttyError.message("This edit requires a video.") }
        // RAW scene development applies only to stills; a video keeps its input. Rendering falls back to
        // Display for a still that is not a Sony RAW.
        if let input, let profile = InputProfile(rawValue: input), grade.input != profile,
           !(profile == .cameraRaw && isVideo) {
            grade.input = profile
            grade.autoAdjustment = nil
        }
        if let rendering { grade.rendering = rendering }
        if let technical {
            grade.technicalLook = try resolve(technical, styles: resolved, into: &grade)
            if grade.technicalLook?.canBeTechnical == false {
                throw LuttyError.message("The input style must be a .cube LUT.")
            }
            grade.autoAdjustment = nil
        }
        if let auto, grade.autoMode != auto {
            grade.autoMode = auto
            grade.autoAdjustment = nil
        }
        if let look {
            grade.look = try resolve(look, styles: resolved, into: &grade)
            if grade.look == nil { grade.strength = 1 }
        }
        if let strength { grade.strength = strength }
        if var layers = styles {
            for index in layers.upserts.indices {
                if let key = layers.upserts[index].styleKey, let style = resolved[key] {
                    layers.upserts[index].styleKey = style.path
                    grade.layerStyles[style.path] = style.cube
                }
            }
            grade.styleLayers = layers.applying(to: grade.styleLayers, fields: Self.styleFields)
        }
        if let crop, let aspect = FrameCrop(rawValue: crop.aspect) {
            grade.crop = aspect
            grade.customCropRatio = crop.customRatio
            if crop.autoFrameMode == nil {
                grade.cropRectangle = crop.rectangle
                if let geometry = crop.geometry { grade.geometry = geometry }
            }
            if let variants = crop.variants { grade.cropVariants = variants }
        }
        if let picture {
            for field in Self.pictureFields {
                if let value = picture[field.name] { grade.picture[keyPath: field.keyPath] = value }
            }
        }
        if let text {
            let overlays = text.applying(to: grade.textOverlays, fields: Self.textFields)
            let affected = Set(text.upserts.map(\.id))
            guard overlays.filter({ affected.contains($0.id) }).allSatisfy(Self.validOverlay) else {
                throw LuttyError.message("The resulting text overlay has an invalid time range.")
            }
            grade.textOverlays = overlays
        }
        if let timeline { try grade.timeline.applyAutomationChange(timeline, sourceDuration: sourceDuration) }
        audio?.apply(to: &grade.audio)
    }

    private func resolve(_ change: StyleChange, styles: [String: ResolvedAutomationStyle], into grade: inout Grade) throws -> Cube? {
        guard let key = change.key else { return nil }
        if let stock = StockLook(rawValue: key) { return Cube(stock: stock) }
        guard let style = styles[key] else { throw LuttyError.message("A workflow style could not be resolved.") }
        grade.layerStyles[style.path] = style.cube
        return style.cube
    }

    private static func validFingerprint(_ value: String) -> Bool {
        value.hasPrefix("sha256:") && value.utf8.count == 71 &&
            value.utf8.dropFirst(7).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validOverlay(_ overlay: TextOverlay) -> Bool {
        overlay.content.utf8.count <= 16_384 && overlay.fontName.utf8.count <= 512 &&
            (overlay.scaleX.map(TextOverlay.canvasScaleRange.contains) ?? true) &&
            (overlay.scaleY.map(TextOverlay.canvasScaleRange.contains) ?? true) &&
            (overlay.start.map { $0.isFinite && $0 >= 0 } ?? true) &&
            (overlay.end.map { $0.isFinite && $0 > (overlay.start ?? 0) } ?? true)
    }

    private static var pictureFields: [(name: String, keyPath: WritableKeyPath<PictureAdjustments, Double>, range: ClosedRange<Double>)] {
        [
            ("exposure", \.exposure, -4...4), ("contrast", \.contrast, -1...1),
            ("brilliance", \.brilliance, -1...1), ("blackPoint", \.blackPoint, -1...1),
            ("saturation", \.saturation, -1...1), ("vibrance", \.vibrance, -1...1),
            ("highlights", \.highlights, -1...1), ("shadows", \.shadows, -1...1),
            ("warmth", \.warmth, -1...1), ("tint", \.tint, -1...1),
            ("definition", \.definition, 0...1), ("noiseReduction", \.noiseReduction, 0...1),
            ("sharpness", \.sharpness, 0...1), ("vignette", \.vignette, 0...1),
        ]
    }

    private static var styleFields: [AutomationField<StyleLayerDecision>] {
        [
            .init("name", \.name), .init("style", \.styleKey), .init("strength", \.strength),
            .init("enabled", \.enabled), .init("mask", \.mask), .init("strokes", \.strokes),
            .init("glow", \.automationGlow), .init("grain", \.automationGrain),
            .init("halation", \.automationHalation),
        ]
    }

    private static var textFields: [AutomationField<TextOverlay>] {
        [
            .init("kind", \.kind), .init("content", \.content), .init("enabled", \.enabled),
            .init("font", \.fontName), .init("fontScale", \.fontScale),
            .init("scaleX", \.scaleX), .init("scaleY", \.scaleY), .init("presetID", \.presetID), .init("color", \.color),
            .init("background", \.background), .init("position", \.position), .init("alignment", \.alignment),
            .init("opacity", \.opacity), .init("start", \.start), .init("end", \.end),
        ]
    }
}

private extension StyleLayerDecision {
    var automationGlow: Double {
        get { texture?.glow ?? 0 }
        set {
            var value = texture ?? StyleTexture()
            value.glow = newValue
            texture = value
        }
    }

    var automationGrain: Double {
        get { texture?.grain ?? 0 }
        set {
            var value = texture ?? StyleTexture()
            value.grain = newValue
            texture = value
        }
    }

    var automationHalation: Double {
        get { texture?.halation ?? 0 }
        set {
            var value = texture ?? StyleTexture()
            value.halation = newValue
            texture = value
        }
    }
}

fileprivate struct ResolvedAutomationStyle: Sendable {
    let path: String
    let cube: Cube
}

private struct AutomationField<Value> {
    let name: String
    let differs: (Value, Value) -> Bool
    let copy: (inout Value, Value) -> Void

    init<Field: Equatable>(_ name: String, _ keyPath: WritableKeyPath<Value, Field>) {
        self.name = name
        differs = { $0[keyPath: keyPath] != $1[keyPath: keyPath] }
        copy = { $0[keyPath: keyPath] = $1[keyPath: keyPath] }
    }
}

private struct AutomationStackChange<Item: Codable & Equatable & Identifiable & Sendable>: Codable, Sendable where Item.ID == UUID {
    var upserts: [Item]
    let removes: [UUID]
    let order: [UUID]?
    let changedFields: [String: [String]]?

    static func capture(before: [Item], after: [Item], fields: [AutomationField<Item>]) throws -> Self? {
        guard before != after else { return nil }
        let previous = before.map(\.id)
        let next = after.map(\.id)
        let nextIDs = Set(next)
        guard Set(previous).count == previous.count, nextIDs.count == next.count else {
            throw LuttyError.message("Layers and overlays need distinct identifiers.")
        }
        let original = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        let upserts = after.filter { original[$0.id] != $0 }
        var changed: [String: [String]] = [:]
        for update in upserts {
            if let before = original[update.id] {
                changed[update.id.uuidString] = fields.filter { $0.differs(before, update) }.map(\.name)
            }
        }
        return Self(upserts: upserts, removes: previous.filter { !nextIDs.contains($0) },
                    order: previous == next ? nil : next, changedFields: changed.isEmpty ? nil : changed)
    }

    func validate(fields: [AutomationField<Item>]) throws {
        let upsertIDs = Set(upserts.map(\.id))
        let removalIDs = Set(removes)
        let orderedIDs = Set(order ?? [])
        guard upserts.count <= 2_048, removes.count <= 2_048, orderedIDs.count <= 2_048,
              upsertIDs.count == upserts.count, removalIDs.count == removes.count,
              order == nil || orderedIDs.count == order?.count, upsertIDs.isDisjoint(with: removalIDs),
              orderedIDs.isDisjoint(with: removalIDs) else {
            throw LuttyError.message("The workflow contains an invalid layer or overlay change.")
        }
        if let changedFields {
            let names = Set(fields.map(\.name))
            guard changedFields.allSatisfy({ id, changes in
                UUID(uuidString: id).map { $0.uuidString == id && upsertIDs.contains($0) } == true &&
                    !changes.isEmpty && Set(changes).count == changes.count && Set(changes).isSubset(of: names)
            }) else { throw LuttyError.message("The workflow contains an invalid layer or overlay field.") }
        }
    }

    func applying(to original: [Item], fields: [AutomationField<Item>]) -> [Item] {
        let removed = Set(removes)
        let updates = Dictionary(uniqueKeysWithValues: upserts.map { ($0.id, $0) })
        let originalIDs = Set(original.map(\.id))
        var values = original.filter { !removed.contains($0.id) }.map { earlier in
            guard let update = updates[earlier.id] else { return earlier }
            guard let changed = changedFields?[earlier.id.uuidString] else { return update }
            var merged = earlier
            for field in fields where changed.contains(field.name) { field.copy(&merged, update) }
            return merged
        }
        values += upserts.filter { !originalIDs.contains($0.id) }
        guard let order else { return values }
        let indexed = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let requested = Set(order)
        let slots = values.indices.filter { requested.contains(values[$0].id) }
        for (slot, item) in zip(slots, order.compactMap { indexed[$0] }) { values[slot] = item }
        return values
    }
}
