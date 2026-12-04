import CryptoKit
import Foundation

public enum RecipeGroup: String, CaseIterable, Codable, Hashable, Sendable {
    case styles, picture, crop, auto, audio

    public var title: String {
        switch self {
        case .styles: "Style Layers"
        case .picture: "Picture Adjustments"
        case .crop: "Crop"
        case .auto: "Auto"
        case .audio: "Audio"
        }
    }
}

public enum MediaMark: String, CaseIterable, Codable, Sendable {
    case unmarked, pick, reject

    public var title: String { rawValue.capitalized }
}

public struct PortableEditRecipe: Codable, Identifiable, Sendable {
    /// The newest recipe format this build reads. Version 2 keeps the creative style slot apart from the style layers
    /// and records the content of the LUTs that darktable and RawTherapee presets reference. A recipe with neither is
    /// still written as version 1, so older builds read it; they refuse a version 2 recipe instead of misreading it.
    public static let currentVersion = 2

    public let id: UUID
    public let name: String
    public private(set) var version: Int

    private var styleLayers: [StyleLayerDecision]?
    private var picture: PictureAdjustments?
    private var crop: Crop?
    private var auto: AutoMode?
    private var audio: AudioEdits?
    private var references: [String: String]?
    /// The creative style slot (version 2). A darktable exposure at its head runs on scene light ahead of the
    /// rendering, so it is not the same edit as a style layer. Version 1 recipes folded it into the first layer.
    private var look: CreativeSlot?
    /// For each recorded preset fingerprint, the LUTs it references, by the reference the preset writes, with the
    /// fingerprint of the content baked into the look or `Cube.unavailableLUT` (version 2).
    private var lutDependencies: [String: [String: String]]?

    private struct CreativeSlot: Codable, Sendable {
        let name: String
        var styleKey: String
        let strength: Double
    }

    private struct Crop: Codable, Sendable {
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
        if picture != nil { groups.insert(.picture) }
        if crop != nil { groups.insert(.crop) }
        if auto != nil { groups.insert(.auto) }
        if audio != nil { groups.insert(.audio) }
        return groups
    }

    public init(name: String, grade: Grade, groups: Set<RecipeGroup>, autoFrame: Bool = false) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !groups.isEmpty else {
            throw LuttyError.message("Name the recipe and select at least one edit group.")
        }
        id = UUID()
        self.name = title
        version = 1
        if groups.contains(.picture) { picture = grade.picture }
        if groups.contains(.crop) {
            crop = Crop(aspect: grade.crop.rawValue,
                        rectangle: autoFrame ? nil : grade.cropRectangle,
                        customRatio: grade.crop == .custom ? grade.effectiveCropRatio : nil,
                        variants: grade.cropVariants.isEmpty ? nil : grade.cropVariants,
                        geometry: (autoFrame || grade.geometry.isIdentity) ? nil : grade.geometry.normalized,
                        autoFrame: autoFrame ? true : nil)
        }
        if groups.contains(.auto) { auto = grade.autoMode }
        if groups.contains(.audio) { audio = grade.audio }
        guard groups.contains(.styles) else { return }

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
        var layers = grade.styleLayers
        for index in layers.indices {
            if let key = layers[index].styleKey { layers[index].styleKey = try portable(key) }
        }
        if let key = slot?.styleKey { slot?.styleKey = try portable(key) }
        styleLayers = layers
        look = slot
        if !titles.isEmpty { references = titles }
        if !dependencies.isEmpty { lutDependencies = dependencies }
        if look != nil || lutDependencies != nil { version = 2 }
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
        let groups = groups.intersection(requestedGroups)
        guard !groups.isEmpty else { throw LuttyError.message("This recipe has none of the selected edit groups.") }
        var layers: [StyleLayerDecision]?
        var creative: Prepared.Creative?
        var resolvedStyles: [String: Cube] = [:]
        if groups.contains(.styles) {
            let recorded = styleLayers ?? []
            if let look {
                guard look.strength.isFinite, (0...1).contains(look.strength) else {
                    throw LuttyError.message("The recipe's style strength is out of range.")
                }
            }
            let keys = recorded.compactMap(\.styleKey) + (look.map { [$0.styleKey] } ?? [])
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
                layers = recorded.map { item in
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
                            autoFrame: crop.autoFrame == true)
        }
        let sound = groups.contains(.audio) ? audio : nil
        guard sound?.isValid ?? true else { throw LuttyError.message("The recipe's audio adjustments are out of range.") }
        return Prepared(layers: layers, creative: creative, styles: resolvedStyles,
                        picture: groups.contains(.picture) ? picture : nil,
                        framing: framing, auto: groups.contains(.auto) ? auto : nil, audio: sound)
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
        }

        fileprivate struct Creative: Sendable {
            let style: Cube
            let strength: Double
        }

        fileprivate let layers: [StyleLayerDecision]?
        fileprivate let creative: Creative?
        fileprivate let styles: [String: Cube]
        fileprivate let picture: PictureAdjustments?
        fileprivate let framing: Framing?
        fileprivate let auto: AutoMode?
        fileprivate let audio: AudioEdits?

        public var runsAutoFrame: Bool { framing?.autoFrame == true }

        /// The target's own settings outside the recipe's groups are kept, including saved per-aspect crops when
        /// the recipe's crop has none.
        public func applying(to existing: Grade) -> Grade {
            var grade = existing
            if let layers {
                grade.look = creative?.style
                grade.strength = creative?.strength ?? 1
                grade.styleLayers = layers
                grade.layerStyles.merge(styles) { _, resolved in resolved }
            }
            if let picture { grade.picture = picture }
            if let audio { grade.audio = audio }
            if let framing {
                grade.crop = framing.aspect
                grade.customCropRatio = framing.customRatio
                if !framing.autoFrame {
                    grade.cropRectangle = framing.rectangle
                    grade.geometry = framing.geometry
                }
                if !framing.variants.isEmpty {
                    grade.cropVariants = framing.variants
                }
            }
            if let auto, auto != grade.autoMode {
                grade.autoMode = auto
                grade.autoAdjustment = nil
            }
            return grade
        }
    }

    static func styleFingerprint(of url: URL) throws -> String {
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
