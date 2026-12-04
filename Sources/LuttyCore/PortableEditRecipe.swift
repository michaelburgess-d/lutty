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
    public let id: UUID
    public let name: String
    public let version: Int

    private var styleLayers: [StyleLayerDecision]?
    private var picture: PictureAdjustments?
    private var crop: Crop?
    private var auto: AutoMode?
    private var audio: AudioEdits?
    private var references: [String: String]?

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
        styleLayers?.contains { layer in
            layer.styleKey.map { StockLook(rawValue: $0) == nil } ?? false
        } ?? false
    }

    public var groups: Set<RecipeGroup> {
        var groups: Set<RecipeGroup> = []
        if styleLayers != nil { groups.insert(.styles) }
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

        var layers = grade.styleLayers
        if let look = grade.look {
            let key: String
            if look.kind == .stock, let stock = StockLook(name: look.title) {
                key = stock.rawValue
            } else if let path = grade.layerStyles.first(where: { $0.value.id == look.id })?.key {
                key = path
            } else {
                throw LuttyError.message("Import the style \(look.title) before including it in a portable recipe.")
            }
            layers.insert(StyleLayerDecision(name: look.title, styleKey: key, strength: grade.strength), at: 0)
        }

        var keys: [String: String] = [:]
        var titles: [String: String] = [:]
        for index in layers.indices {
            guard let key = layers[index].styleKey, StockLook(rawValue: key) == nil else { continue }
            if let cached = keys[key] {
                layers[index].styleKey = cached
                continue
            }
            let url = URL(fileURLWithPath: key)
            let fingerprint = try Self.styleFingerprint(of: url)
            keys[key] = fingerprint
            titles[fingerprint] = grade.layerStyles[key]?.title ?? url.deletingPathExtension().lastPathComponent
            layers[index].styleKey = fingerprint
        }
        styleLayers = layers
        if !titles.isEmpty { references = titles }
    }

    public func prepared(groups requestedGroups: Set<RecipeGroup>, availableStyles: [String: Cube]) throws -> Prepared {
        try prepared(groups: requestedGroups, stylePaths: Array(availableStyles.keys)) { availableStyles[$0] }
    }

    public func prepared(groups requestedGroups: Set<RecipeGroup>, stylePaths: [String],
                         loadStyle: (String) throws -> Cube?) throws -> Prepared {
        guard version == 1 else { throw LuttyError.message("This recipe requires a newer version of Lutty.") }
        let groups = groups.intersection(requestedGroups)
        guard !groups.isEmpty else { throw LuttyError.message("This recipe has none of the selected edit groups.") }
        var layers: [StyleLayerDecision]?
        var resolvedStyles: [String: Cube] = [:]
        if groups.contains(.styles), let styleLayers {
            let dependencies = Set(styleLayers.compactMap(\.styleKey).filter { StockLook(rawValue: $0) == nil })
            if !dependencies.isEmpty {
                var paths: [String: String] = [:]
                for path in stylePaths.sorted() {
                    try Task.checkCancellation()
                    guard let fingerprint = try? Self.styleFingerprint(of: URL(fileURLWithPath: path)),
                          dependencies.contains(fingerprint), paths[fingerprint] == nil,
                          let style = try loadStyle(path) else { continue }
                    paths[fingerprint] = path
                    resolvedStyles[path] = style
                    if paths.count == dependencies.count { break }
                }
                let missing = dependencies.subtracting(paths.keys).sorted().map { references?[$0] ?? $0 }
                guard missing.isEmpty else {
                    throw LuttyError.message("Import the missing recipe styles: \(missing.joined(separator: ", ")).")
                }
                layers = styleLayers.map { item in
                    var layer = item
                    if let key = layer.styleKey, let path = paths[key] { layer.styleKey = path }
                    return layer
                }
            } else {
                layers = styleLayers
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
        return Prepared(layers: layers, styles: resolvedStyles, picture: groups.contains(.picture) ? picture : nil,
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

        fileprivate let layers: [StyleLayerDecision]?
        fileprivate let styles: [String: Cube]
        fileprivate let picture: PictureAdjustments?
        fileprivate let framing: Framing?
        fileprivate let auto: AutoMode?
        fileprivate let audio: AudioEdits?

        public var runsAutoFrame: Bool { framing?.autoFrame == true }

        public func applying(to existing: Grade) -> Grade {
            var grade = existing
            if let layers {
                grade.look = nil
                grade.strength = 1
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
        return "sha256:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
