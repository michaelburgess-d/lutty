import CoreGraphics
import CoreImage
import Foundation

/// Lenient semantic mask kind. Unknown raw values decode cleanly and render as unsupported/skipped
/// so future mask kinds (click, depth, camera mattes) never break loading older builds.
public struct SmartMaskKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let subject = Self(rawValue: "subject")
    public static let person = Self(rawValue: "person")

    public var isSupported: Bool {
        self == .subject || self == .person
    }

    public var title: String {
        switch self {
        case .subject: "Subject"
        case .person: "Person"
        default: rawValue.isEmpty ? "Smart Mask" : rawValue.capitalized
        }
    }

    package var featureID: String {
        switch self {
        case .subject: "masks.foreground"
        case .person: "masks.person"
        default: "masks.\(rawValue)"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// CPU-only post-processing applied to a cached smart matte at matte resolution.
/// Not part of the cache key so slider drags never re-run Vision.
public struct SmartMaskRefinement: Codable, Hashable, Sendable {
    public static let featherRange: ClosedRange<Double> = 0.0...1.0
    public static let expandRange: ClosedRange<Double> = -0.5...0.5
    public static let algorithmVersion = 1

    public var invert: Bool
    /// 0...1 -> Gaussian blur sigma = feather * 0.03 * matte short edge.
    public var feather: Double
    /// -0.5...0.5 -> dilate/erode radius = |expand| * 0.2 * matte short edge.
    public var expand: Double

    public init(invert: Bool = false, feather: Double = 0.0, expand: Double = 0.0) {
        self.invert = invert
        self.feather = feather
        self.expand = expand
    }

    private enum CodingKeys: String, CodingKey {
        case invert, feather, expand
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        invert = try values.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        feather = try values.decodeIfPresent(Double.self, forKey: .feather) ?? 0.0
        expand = try values.decodeIfPresent(Double.self, forKey: .expand) ?? 0.0
    }

    public var isIdentity: Bool {
        !invert && feather == 0 && expand == 0
    }

    public var isValid: Bool {
        feather.isFinite && Self.featherRange.contains(feather) &&
            expand.isFinite && Self.expandRange.contains(expand)
    }

    var cacheFragment: String {
        "\(invert ? 1 : 0):\(feather.bitPattern):\(expand.bitPattern)"
    }
}

/// Persisted smart-mask configuration stored on `StyleLayerDecision.smartMask`.
public struct SmartMaskConfig: Codable, Hashable, Sendable {
    public static let maximumInstances = 4

    public var kind: SmartMaskKind
    /// 1-based, sorted, distinct, at most 4; nil selects all detected instances.
    public var instances: [Int]?
    /// Video analysis frame in source seconds; nil for stills or first retained frame.
    public var sourceTime: Double?
    public var refinement: SmartMaskRefinement

    public struct Identity: Hashable, Sendable {
        public let kind: SmartMaskKind
        public let instances: [Int]?
        public let sourceTimeMilliseconds: Int64?

        public init(kind: SmartMaskKind, instances: [Int]? = nil, sourceTimeMilliseconds: Int64? = nil) {
            self.kind = kind
            self.instances = instances
            self.sourceTimeMilliseconds = sourceTimeMilliseconds
        }
    }

    public init(kind: SmartMaskKind, instances: [Int]? = nil, sourceTime: Double? = nil,
                refinement: SmartMaskRefinement = SmartMaskRefinement()) {
        self.kind = kind
        self.instances = instances
        self.sourceTime = sourceTime
        self.refinement = refinement
    }

    private enum CodingKeys: String, CodingKey {
        case kind, instances, sourceTime, refinement
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(SmartMaskKind.self, forKey: .kind)
        instances = try values.decodeIfPresent([Int].self, forKey: .instances)
        sourceTime = try values.decodeIfPresent(Double.self, forKey: .sourceTime)
        refinement = try values.decodeIfPresent(SmartMaskRefinement.self, forKey: .refinement) ?? SmartMaskRefinement()
    }

    /// Excludes refinement so slider drags reuse the same cached matte.
    public var identity: Identity {
        let normalizedInstances = instances.flatMap { values -> [Int]? in
            let sorted = Array(Set(values)).sorted()
            return sorted.isEmpty ? nil : sorted
        }
        let milliseconds: Int64? = if let sourceTime, sourceTime.isFinite {
            Int64((sourceTime * 1000.0).rounded())
        } else {
            nil
        }
        return Identity(kind: kind, instances: normalizedInstances, sourceTimeMilliseconds: milliseconds)
    }
}

/// Mask picker choices in display order.
public enum StyleMaskChoice: String, CaseIterable, Identifiable, Sendable {
    case whole, subject, person, click, brush

    public var id: Self { self }

    public var title: String {
        switch self {
        case .whole: "Whole"
        case .subject: "Subject"
        case .person: "Person"
        case .click: "Click"
        case .brush: "Brush"
        }
    }

    public var isAvailable: Bool { self != .click }

    public var unavailableReason: String? {
        self == .click ? "Coming with the Subject Masks model" : nil
    }
}

/// Preview-only mask overlay mode; never applied during export.
public enum MaskOverlayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, ruby, outline, alpha

    public var id: Self { self }

    public var title: String {
        switch self {
        case .off: "Off"
        case .ruby: "Ruby"
        case .outline: "Outline"
        case .alpha: "Alpha"
        }
    }
}

/// Preview-only overlay target passed to `ViewerRenderFrame` and `GradeEngine.render`.
public struct StyleMaskOverlay: Equatable, Sendable {
    public var layerID: UUID
    public var mode: MaskOverlayMode

    public init(layerID: UUID, mode: MaskOverlayMode) {
        self.layerID = layerID
        self.mode = mode
    }
}

/// UI status reported per layer during smart-mask analysis and display.
public enum SmartMaskStatus: Equatable, Sendable {
    case idle
    case analysing(kind: SmartMaskKind)
    case ready(instanceCount: Int, coverage: Double, isVideo: Bool, sourceTime: Double?, frameRemoved: Bool)
    case empty(kind: SmartMaskKind)
    case failed(String)

    public var message: String {
        switch self {
        case .idle:
            return ""
        case .analysing(let kind):
            return "Finding \(kind.rawValue)…"
        case .ready(_, _, let isVideo, _, let frameRemoved):
            if !isVideo { return "On-device · Ready" }
            return frameRemoved
                ? "On-device · Ready · Frame outside cut"
                : "On-device · Ready · Current frame only"
        case .empty(let kind):
            return "No \(kind.rawValue) found in this frame"
        case .failed(let reason):
            return reason
        }
    }
}

extension StyleLayerDecision {
    /// Picker choice representing this layer's mask. Legacy `.inverseBrush` maps to `.brush`.
    public var maskChoice: StyleMaskChoice {
        switch mask {
        case .whole:
            return .whole
        case .brush, .inverseBrush:
            return .brush
        case .smart:
            switch smartMask?.kind {
            case .subject: return .subject
            case .person: return .person
            default: return .whole
            }
        }
    }

    /// True when the layer's mask is inverted (`.inverseBrush` or smart mask with `refinement.invert`).
    public var maskInverted: Bool {
        switch mask {
        case .inverseBrush: true
        case .smart: smartMask?.refinement.invert ?? false
        case .whole, .brush: false
        }
    }
}

/// Pure helpers that enforce the invariant `layer.mask == .smart <=> layer.smartMask != nil`.
public enum SmartMaskEditing {
    public static func apply(_ config: SmartMaskConfig, to layer: inout StyleLayerDecision) {
        layer.mask = .smart
        layer.smartMask = config
    }

    /// Switches a layer to `.whole` or `.brush`. Switching to `.brush` preserves any active invert flag.
    public static func setChoice(_ choice: StyleMaskChoice, on layer: inout StyleLayerDecision) {
        switch choice {
        case .whole:
            layer.mask = .whole
            layer.smartMask = nil
        case .brush:
            let inverted = layer.maskInverted
            layer.mask = inverted ? .inverseBrush : .brush
            layer.smartMask = nil
        case .subject, .person, .click:
            break
        }
    }

    public static func setInverted(_ on: Bool, on layer: inout StyleLayerDecision) {
        if layer.mask.usesBrush {
            layer.mask = on ? .inverseBrush : .brush
        } else if layer.mask == .smart {
            layer.smartMask?.refinement.invert = on
        }
    }

    /// Strips source-specific instance indices and video frame time for Automation and portable recipes.
    public static func portable(_ layer: StyleLayerDecision) -> StyleLayerDecision {
        var copy = layer
        if copy.mask == .smart, var config = copy.smartMask {
            config.instances = nil
            config.sourceTime = nil
            copy.smartMask = config
        } else if copy.mask != .smart {
            copy.smartMask = nil
        }
        return copy
    }

    public static func validate(_ layer: StyleLayerDecision) throws {
        if layer.mask == .smart {
            guard let config = layer.smartMask else {
                throw LuttyError.message("A smart mask layer requires smartMask configuration.")
            }
            let kind = config.kind.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kind.isEmpty, config.kind.rawValue.utf8.count <= 64 else {
                throw LuttyError.message("The smart mask kind is invalid.")
            }
            guard config.refinement.isValid else {
                throw LuttyError.message("Smart mask feather must be between 0 and 1, and expand between -0.5 and 0.5.")
            }
            if let instances = config.instances {
                guard !instances.isEmpty, instances.count <= SmartMaskConfig.maximumInstances,
                      instances.allSatisfy({ (1...SmartMaskConfig.maximumInstances).contains($0) }),
                      instances == Array(Set(instances)).sorted() else {
                    throw LuttyError.message("Smart mask instances must be 1 to \(SmartMaskConfig.maximumInstances), sorted and distinct.")
                }
            }
            if let sourceTime = config.sourceTime {
                guard sourceTime.isFinite, sourceTime >= 0 else {
                    throw LuttyError.message("Smart mask sourceTime must be finite and non-negative.")
                }
            }
        } else if layer.smartMask != nil {
            throw LuttyError.message("Only smart mask layers can carry smartMask configuration.")
        }
    }

    /// Coalescing key when an edit changes only a smart mask's feather or expand slider.
    public static func refinementEditKey(from old: StyleLayerDecision, to new: StyleLayerDecision) -> String? {
        guard old.id == new.id, old.mask == .smart, new.mask == .smart,
              let oldConfig = old.smartMask, let newConfig = new.smartMask, old != new else {
            return nil
        }
        var featherProbe = old
        featherProbe.smartMask?.refinement.feather = newConfig.refinement.feather
        if featherProbe == new && oldConfig.refinement.feather != newConfig.refinement.feather {
            return "mask-feather.\(new.id.uuidString)"
        }
        var expandProbe = old
        expandProbe.smartMask?.refinement.expand = newConfig.refinement.expand
        if expandProbe == new && oldConfig.refinement.expand != newConfig.refinement.expand {
            return "mask-expand.\(new.id.uuidString)"
        }
        return nil
    }
}

/// Immutable runtime matte held on `Grade.smartMattes`; never persisted, never in undo history.
public final class SmartMatte: @unchecked Sendable, Equatable {
    /// `AnalysisCacheKey.digest`, verifying this matte belongs to the current source and analysis parameters.
    public let key: String
    /// 8-bit grayscale, oriented, full uncropped source frame, at most 1024 px on the long edge.
    public let image: CGImage
    public let instanceCount: Int
    public let coverage: Double
    public let frameTime: Double?
    public let isEmpty: Bool
    public let modelID: String

    public init(key: String, image: CGImage, instanceCount: Int, coverage: Double,
                frameTime: Double? = nil, isEmpty: Bool? = nil, modelID: String = "") {
        self.key = key
        self.image = image
        self.instanceCount = instanceCount
        self.coverage = coverage
        self.frameTime = frameTime
        self.isEmpty = isEmpty ?? (coverage <= 0)
        self.modelID = modelID
    }

    public static func == (lhs: SmartMatte, rhs: SmartMatte) -> Bool {
        lhs.key == rhs.key
    }
}

/// Bounded runtime matte map on `Grade`, keyed by `SmartMaskConfig.Identity`.
public struct SmartMatteSet: Equatable, Sendable {
    public static let capacity = 8

    private struct Entry: Equatable, Sendable {
        let id: SmartMaskConfig.Identity
        let matte: SmartMatte
    }

    private var entries: [Entry] = []

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    public var keys: [String] { entries.map(\.matte.key) }

    /// Unique active smart-mask identities in layer order, capped to `capacity` so preview and export resolve the same set.
    public static func activeIdentities(in layers: [StyleLayerDecision]) -> [SmartMaskConfig.Identity] {
        var seen: Set<SmartMaskConfig.Identity> = []
        var result: [SmartMaskConfig.Identity] = []
        for layer in layers where layer.enabled && layer.mask == .smart && layer.hasActiveContent {
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
            guard strength > 0, let config = layer.smartMask, config.kind.isSupported else { continue }
            if seen.insert(config.identity).inserted {
                result.append(config.identity)
                if result.count == capacity { break }
            }
        }
        return result
    }

    public func matte(for config: SmartMaskConfig) -> SmartMatte? {
        matte(for: config.identity)
    }

    public func matte(for id: SmartMaskConfig.Identity) -> SmartMatte? {
        entries.first(where: { $0.id == id })?.matte
    }

    public mutating func insert(_ matte: SmartMatte, for id: SmartMaskConfig.Identity) {
        entries.removeAll { $0.id == id }
        entries.append(Entry(id: id, matte: matte))
        if entries.count > Self.capacity {
            entries.removeFirst(entries.count - Self.capacity)
        }
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.entries.count == rhs.entries.count else { return false }
        for entry in lhs.entries {
            guard rhs.matte(for: entry.id) == entry.matte else { return false }
        }
        return true
    }
}

/// Preview-only mask overlay compositing (Ruby, Outline, Alpha).
enum SmartMaskOverlayRenderer {
    static func apply(_ mode: MaskOverlayMode, mask: CIImage, to image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return image }
        switch mode {
        case .off:
            return image
        case .ruby:
            return rubyKernel?.apply(extent: extent, arguments: [image, mask]) ?? image
        case .outline:
            let shortEdge = min(extent.width, extent.height)
            let radius = min(4.0, max(1.5, shortEdge * 0.003))
            let edge = mask.clampedToExtent()
                .applyingFilter("CIMorphologyGradient", parameters: ["inputRadius": radius])
                .cropped(to: extent)
            return outlineKernel?.apply(extent: extent, arguments: [image, edge]) ?? image
        case .alpha:
            return alphaKernel?.apply(extent: extent, arguments: [mask]) ?? image
        }
    }

    private static let rubyKernel = CIColorKernel(source: """
        kernel vec4 rubyOverlay(__sample pixel, __sample mask) {
            vec4 p = unpremultiply(pixel);
            float outside = 1.0 - clamp(mask.r, 0.0, 1.0);
            vec3 tinted = mix(p.rgb, vec3(0.95, 0.12, 0.14), outside * 0.45);
            return premultiply(vec4(tinted, p.a));
        }
        """)

    private static let outlineKernel = CIColorKernel(source: """
        kernel vec4 outlineOverlay(__sample pixel, __sample edge) {
            vec4 p = unpremultiply(pixel);
            float strength = clamp(edge.r * 1.6, 0.0, 1.0);
            vec3 tinted = mix(p.rgb, vec3(0.05, 0.85, 1.0), strength * 0.9);
            return premultiply(vec4(tinted, p.a));
        }
        """)

    private static let alphaKernel = CIColorKernel(source: """
        kernel vec4 alphaOverlay(__sample mask) {
            float m = clamp(mask.r, 0.0, 1.0);
            return vec4(m, m, m, 1.0);
        }
        """)
}
