import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// Cross-workstream aliases matching Plan 15 shared API contracts while preserving existing `MaskTrack*` types.
public typealias SmartMaskTimeRange = MaskTrackRange
public typealias SmartMaskTrackScope = MaskTrackScope

/// Where a smart matte came from: on-device ML model (Vision / SAM 2.1) or camera-embedded ImageIO auxiliary matte.
public enum SmartMaskOrigin: String, Codable, Hashable, Sendable {
    case model
    case cameraAuxiliary

    public var cliName: String {
        switch self {
        case .model: "model"
        case .cameraAuxiliary: "camera"
        }
    }
}

/// Lenient semantic mask kind. Unknown raw values decode cleanly and render as unsupported/skipped
/// so future mask kinds never break loading older builds.
public struct SmartMaskKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let subject = Self(rawValue: "subject")
    public static let person = Self(rawValue: "person")
    public static let click = Self(rawValue: "click")
    /// Plan 15 tracked object mask bound via `SmartMaskConfig.objectTrack`.
    public static let object = Self(rawValue: "object")
    /// Plan 11 depth-range mask driven by the shared cached depth map.
    public static let depth = Self(rawValue: "depth")
    /// Plan 94 camera-made ImageIO semantic segmentation mattes.
    public static let cameraHair = Self(rawValue: "hair")
    public static let cameraSkin = Self(rawValue: "skin")
    public static let cameraSky = Self(rawValue: "sky")

    public var isCameraAuxiliary: Bool {
        self == .cameraHair || self == .cameraSkin || self == .cameraSky
    }

    public var isSupported: Bool {
        self == .subject || self == .person || self == .click || self == .object || self == .depth || isCameraAuxiliary
    }

    public var title: String {
        switch self {
        case .subject: "Subject"
        case .person: "Person"
        case .click: "Click"
        case .object: "Object"
        case .depth: "Depth"
        case .cameraHair: "Hair"
        case .cameraSkin: "Skin"
        case .cameraSky: "Sky"
        default: rawValue.isEmpty ? "Smart Mask" : rawValue.capitalized
        }
    }

    package var featureID: String {
        switch self {
        case .subject: "masks.foreground"
        case .person: "masks.person"
        case .click: "masks.click"
        case .object: "objects.matte"
        case .depth: "depth.map"
        case .cameraHair: "masks.camera.hair"
        case .cameraSkin: "masks.camera.skin"
        case .cameraSky: "masks.camera.sky"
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

/// Interactive point or bounding-box prompt in normalized `[0, 1]^2` oriented source space (top-left origin).
public struct SmartMaskPrompt: Codable, Hashable, Sendable, Identifiable {
    /// SAM 2.1 `MaskDecoder` enumerated `sparse_embedding` shapes stop at `[1, 15, 256]`,
    /// where `sparse_embeddings` length is `N + 1`, capping total prompt tokens at 14.
    public static let maximumTokens = 14

    public enum Kind: Codable, Hashable, Sendable {
        case point(x: Double, y: Double, positive: Bool)
        case box(x: Double, y: Double, width: Double, height: Double)

        public var tokenCount: Int {
            switch self {
            case .point: 1
            case .box: 2
            }
        }

        public var isValid: Bool {
            switch self {
            case let .point(x, y, _):
                return x.isFinite && y.isFinite && (0.0...1.0).contains(x) && (0.0...1.0).contains(y)
            case let .box(x, y, width, height):
                return x.isFinite && y.isFinite && width.isFinite && height.isFinite &&
                    (0.0...1.0).contains(x) && (0.0...1.0).contains(y) &&
                    width > 0 && height > 0 &&
                    x + width <= 1.0 + 1e-6 && y + height <= 1.0 + 1e-6
            }
        }
    }

    /// Quantized, UUID-free representation used for cache identity and deduplication.
    public struct Canonical: Hashable, Sendable, Codable {
        public let type: String
        public let a: Int64
        public let b: Int64
        public let c: Int64
        public let d: Int64
        public let positive: Bool

        public init(from kind: Kind) {
            func q(_ v: Double) -> Int64 {
                Int64((min(1.0, max(0.0, v)) * 1_000_000.0).rounded())
            }
            switch kind {
            case let .point(x, y, positive):
                self.type = "point"
                self.a = q(x)
                self.b = q(y)
                self.c = 0
                self.d = 0
                self.positive = positive
            case let .box(x, y, width, height):
                self.type = "box"
                self.a = q(x)
                self.b = q(y)
                self.c = q(width)
                self.d = q(height)
                self.positive = true
            }
        }
    }

    public let id: UUID
    public var kind: Kind
    /// Optional source-timeline seconds for video keyframes; `nil` for stills.
    public var sourceTime: Double?
    public var segmentID: UUID?

    public init(id: UUID = UUID(), kind: Kind, sourceTime: Double? = nil, segmentID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.sourceTime = sourceTime
        self.segmentID = segmentID
    }

    public var tokenCount: Int { kind.tokenCount }

    public var isValid: Bool {
        guard kind.isValid else { return false }
        if let sourceTime {
            guard sourceTime.isFinite, sourceTime >= 0 else { return false }
        }
        return true
    }

    public var canonical: Canonical { Canonical(from: kind) }
}

/// Matte post-processing applied to a cached smart matte at matte resolution.
/// Not part of the cache key so slider drags never re-run Vision or SAM 2.1.
public struct SmartMaskRefinement: Codable, Hashable, Sendable {
    public static let featherRange: ClosedRange<Double> = 0.0...1.0
    public static let expandRange: ClosedRange<Double> = -0.5...0.5
    public static let cleanBlackRange: ClosedRange<Double> = 0.0...1.0
    public static let cleanWhiteRange: ClosedRange<Double> = 0.0...1.0
    public static let temporalSmoothingRange: ClosedRange<Double> = 0.0...1.0
    public static let cutFadeFramesRange: ClosedRange<Int> = 0...30
    public static let algorithmVersion = 3

    public var invert: Bool
    /// 0...1 -> Gaussian blur sigma = feather * 0.03 * matte short edge.
    public var feather: Double
    /// -0.5...0.5 -> circular dilate/erode radius = |expand| * 0.2 * matte short edge.
    public var expand: Double
    /// 3-channel RGB guided-filter edge snapping against source color (hair, fur, foliage).
    public var fineEdges: Bool
    /// 0...1 -> matte black-point choke clipping faint background veil to 0.
    public var cleanBlack: Double
    /// 0...1 -> matte white-point choke pushing near-foreground holes to 1.
    public var cleanWhite: Double
    /// 0...1 -> temporal deflicker / smoothing weight for tracked video masks.
    public var temporalSmoothing: Double
    /// 0...30 -> smooth fade-in / fade-out ramp in frames at tracked range boundaries and cuts.
    public var cutFadeFrames: Int

    public init(
        invert: Bool = false,
        feather: Double = 0.0,
        expand: Double = 0.0,
        fineEdges: Bool = false,
        cleanBlack: Double = 0.0,
        cleanWhite: Double = 0.0,
        temporalSmoothing: Double = 0.0,
        cutFadeFrames: Int = 0
    ) {
        self.invert = invert
        self.feather = feather
        self.expand = expand
        self.fineEdges = fineEdges
        self.cleanBlack = cleanBlack
        self.cleanWhite = cleanWhite
        self.temporalSmoothing = temporalSmoothing
        self.cutFadeFrames = cutFadeFrames
    }

    private enum CodingKeys: String, CodingKey {
        case invert, feather, expand, fineEdges, cleanBlack, cleanWhite, temporalSmoothing, cutFadeFrames
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        invert = try values.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        feather = try values.decodeIfPresent(Double.self, forKey: .feather) ?? 0.0
        expand = try values.decodeIfPresent(Double.self, forKey: .expand) ?? 0.0
        fineEdges = try values.decodeIfPresent(Bool.self, forKey: .fineEdges) ?? false
        cleanBlack = try values.decodeIfPresent(Double.self, forKey: .cleanBlack) ?? 0.0
        cleanWhite = try values.decodeIfPresent(Double.self, forKey: .cleanWhite) ?? 0.0
        temporalSmoothing = try values.decodeIfPresent(Double.self, forKey: .temporalSmoothing) ?? 0.0
        cutFadeFrames = try values.decodeIfPresent(Int.self, forKey: .cutFadeFrames) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(invert, forKey: .invert)
        try container.encode(feather, forKey: .feather)
        try container.encode(expand, forKey: .expand)
        if fineEdges {
            try container.encode(true, forKey: .fineEdges)
        }
        if cleanBlack != 0 {
            try container.encode(cleanBlack, forKey: .cleanBlack)
        }
        if cleanWhite != 0 {
            try container.encode(cleanWhite, forKey: .cleanWhite)
        }
        if temporalSmoothing != 0 {
            try container.encode(temporalSmoothing, forKey: .temporalSmoothing)
        }
        if cutFadeFrames != 0 {
            try container.encode(cutFadeFrames, forKey: .cutFadeFrames)
        }
    }

    public var isIdentity: Bool {
        !invert && feather == 0 && expand == 0 && !fineEdges &&
            cleanBlack == 0 && cleanWhite == 0 && temporalSmoothing == 0 && cutFadeFrames == 0
    }

    /// True when no spatial/tonal per-pixel filter (expand, fineEdges, cleanBlack/White, feather) is active.
    package var isSpatialIdentity: Bool {
        feather == 0 && expand == 0 && !fineEdges && cleanBlack == 0 && cleanWhite == 0
    }

    public var isValid: Bool {
        feather.isFinite && Self.featherRange.contains(feather) &&
            expand.isFinite && Self.expandRange.contains(expand) &&
            cleanBlack.isFinite && Self.cleanBlackRange.contains(cleanBlack) &&
            cleanWhite.isFinite && Self.cleanWhiteRange.contains(cleanWhite) &&
            temporalSmoothing.isFinite && Self.temporalSmoothingRange.contains(temporalSmoothing) &&
            Self.cutFadeFramesRange.contains(cutFadeFrames)
    }

    var cacheFragment: String {
        "\(invert ? 1 : 0):\(feather.bitPattern):\(expand.bitPattern):\(fineEdges ? 1 : 0):\(cleanBlack.bitPattern):\(cleanWhite.bitPattern):\(temporalSmoothing.bitPattern):\(cutFadeFrames)"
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
    /// Interactive click/box prompts for `kind == .click` (capped to 14 tokens).
    public var prompts: [SmartMaskPrompt]
    /// Video `TimelineSegment` IDs that have tracked mask coverage.
    public var trackedSegments: [UUID]
    /// Video `TimelineSegment` IDs explicitly opted out of mask coverage ("Continue Without Mask").
    public var excludedSegments: [UUID]
    /// Optional model version stamp recorded when analyzed.
    public var modelVersion: String?
    /// Depth selection window used when `kind == .depth` (excluded from `Identity` so range drags reuse cached depth).
    public var depthRange: DepthMaskRange?
    /// Bound object track seed keyframes used when `kind == .object`.
    public var objectTrack: ObjectTrackRef?

    public struct Identity: Hashable, Sendable {
        public let kind: SmartMaskKind
        public let instances: [Int]?
        public let sourceTimeMilliseconds: Int64?
        public let prompts: [SmartMaskPrompt.Canonical]
        public let objectTrack: ObjectTrackRef.Identity?

        public init(kind: SmartMaskKind, instances: [Int]? = nil, sourceTimeMilliseconds: Int64? = nil,
                    prompts: [SmartMaskPrompt.Canonical] = [],
                    objectTrack: ObjectTrackRef.Identity? = nil) {
            self.kind = kind
            self.instances = instances
            self.sourceTimeMilliseconds = sourceTimeMilliseconds
            self.prompts = prompts
            self.objectTrack = objectTrack
        }
    }

    public init(kind: SmartMaskKind, instances: [Int]? = nil, sourceTime: Double? = nil,
                refinement: SmartMaskRefinement = SmartMaskRefinement(),
                prompts: [SmartMaskPrompt] = [],
                trackedSegments: [UUID] = [],
                modelVersion: String? = nil,
                depthRange: DepthMaskRange? = nil,
                objectTrack: ObjectTrackRef? = nil,
                excludedSegments: [UUID] = []) {
        self.kind = kind
        self.instances = instances
        self.sourceTime = sourceTime
        self.refinement = refinement
        self.prompts = prompts
        self.trackedSegments = trackedSegments
        self.excludedSegments = excludedSegments
        self.modelVersion = modelVersion
        self.depthRange = depthRange
        self.objectTrack = objectTrack
    }

    private enum CodingKeys: String, CodingKey {
        case kind, instances, sourceTime, refinement, prompts, trackedSegments, excludedSegments, modelVersion, depthRange, objectTrack
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(SmartMaskKind.self, forKey: .kind)
        instances = try values.decodeIfPresent([Int].self, forKey: .instances)
        sourceTime = try values.decodeIfPresent(Double.self, forKey: .sourceTime)
        refinement = try values.decodeIfPresent(SmartMaskRefinement.self, forKey: .refinement) ?? SmartMaskRefinement()
        prompts = try values.decodeIfPresent([SmartMaskPrompt].self, forKey: .prompts) ?? []
        trackedSegments = try values.decodeIfPresent([UUID].self, forKey: .trackedSegments) ?? []
        excludedSegments = try values.decodeIfPresent([UUID].self, forKey: .excludedSegments) ?? []
        modelVersion = try values.decodeIfPresent(String.self, forKey: .modelVersion)
        depthRange = try values.decodeIfPresent(DepthMaskRange.self, forKey: .depthRange)
        objectTrack = try values.decodeIfPresent(ObjectTrackRef.self, forKey: .objectTrack)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encodeIfPresent(instances, forKey: .instances)
        try container.encodeIfPresent(sourceTime, forKey: .sourceTime)
        try container.encode(refinement, forKey: .refinement)
        if !prompts.isEmpty {
            try container.encode(prompts, forKey: .prompts)
        }
        if !trackedSegments.isEmpty {
            try container.encode(trackedSegments, forKey: .trackedSegments)
        }
        if !excludedSegments.isEmpty {
            try container.encode(excludedSegments, forKey: .excludedSegments)
        }
        try container.encodeIfPresent(modelVersion, forKey: .modelVersion)
        try container.encodeIfPresent(depthRange, forKey: .depthRange)
        try container.encodeIfPresent(objectTrack, forKey: .objectTrack)
    }

    public var promptTokenCount: Int {
        prompts.reduce(0) { $0 + $1.tokenCount }
    }

    /// Excludes refinement and tracked segment metadata so slider drags reuse the same cached matte.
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
        let canonicalPrompts = prompts.map(\.canonical)
        return Identity(kind: kind, instances: normalizedInstances,
                        sourceTimeMilliseconds: milliseconds, prompts: canonicalPrompts,
                        objectTrack: objectTrack?.identity)
    }
}

/// Mask picker choices in display order (`Whole`, `Subject`, `Person`, `Click`, `Object`, `Depth`, `Brush`).
public enum StyleMaskChoice: String, CaseIterable, Identifiable, Sendable {
    case whole, subject, person, click, object, depth, brush

    public var id: Self { self }

    public var title: String {
        switch self {
        case .whole: "Whole"
        case .subject: "Subject"
        case .person: "Person"
        case .click: "Click"
        case .object: "Object"
        case .depth: "Depth"
        case .brush: "Brush"
        }
    }

    public var isAvailable: Bool { true }

    public var unavailableReason: String? { nil }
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
public struct StyleMaskOverlay: Equatable, @unchecked Sendable {
    public var layerID: UUID
    public var mode: MaskOverlayMode
    /// Optional preview-only hover candidate matte for `Click` mode; ignored by export.
    public var previewMatte: CGImage?
    /// Revision stamp identifying `previewMatte` for `Equatable` render keys.
    public var previewMatteID: UInt64?
    /// Optional preview-only selective-colour mask highlight; ignored by export.
    public var colourHighlight: ColourHighlightOverlay?
    /// Optional preview-only marks on the pixels that Check Exposure counts as lost; ignored by export.
    public var lostDetail: ExposureCheck?

    /// It shows a layer's own mask, not a colour or lost detail.
    public var isLayerMask: Bool { colourHighlight == nil && lostDetail == nil }

    public init(
        layerID: UUID = UUID(),
        mode: MaskOverlayMode = .off,
        previewMatte: CGImage? = nil,
        previewMatteID: UInt64? = nil,
        colourHighlight: ColourHighlightOverlay? = nil,
        lostDetail: ExposureCheck? = nil
    ) {
        self.layerID = layerID
        self.mode = mode
        self.previewMatte = previewMatte
        self.previewMatteID = previewMatteID
        self.colourHighlight = colourHighlight
        self.lostDetail = lostDetail
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.layerID == rhs.layerID &&
            lhs.mode == rhs.mode &&
            lhs.previewMatteID == rhs.previewMatteID &&
            lhs.previewMatte === rhs.previewMatte &&
            lhs.colourHighlight == rhs.colourHighlight &&
            lhs.lostDetail == rhs.lostDetail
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
            case .click: return .click
            case .object: return .object
            case .depth: return .depth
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
        case .subject, .person, .click, .object, .depth:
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

    /// Strips source-specific instance indices, video frame time, tracked/excluded segments, and clip brush tracks
    /// for Automation and portable recipes. Object-track seed keyframes stay intact because seeds are the portable
    /// representation of an object mask.
    public static func portable(_ layer: StyleLayerDecision) -> StyleLayerDecision {
        var copy = layer
        copy.brushTrack = nil
        if copy.mask == .smart, var config = copy.smartMask {
            config.instances = nil
            config.sourceTime = nil
            config.trackedSegments = []
            config.excludedSegments = []
            config.prompts = config.prompts.map { prompt in
                var p = prompt
                p.sourceTime = nil
                p.segmentID = nil
                return p
            }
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
            guard config.prompts.count <= SmartMaskPrompt.maximumTokens,
                  config.promptTokenCount <= SmartMaskPrompt.maximumTokens else {
                throw LuttyError.message("Smart mask prompts exceed the \(SmartMaskPrompt.maximumTokens)-token limit.")
            }
            for prompt in config.prompts {
                guard prompt.isValid else {
                    throw LuttyError.message("Smart mask prompt coordinates must be finite values within 0...1 with positive box size.")
                }
            }
            guard config.trackedSegments.count <= 4_096 else {
                throw LuttyError.message("Smart mask tracked segment list exceeds the allowed limit.")
            }
            guard config.excludedSegments.count <= 4_096 else {
                throw LuttyError.message("Smart mask excluded segment list exceeds the allowed limit.")
            }
            if let modelVersion = config.modelVersion {
                guard modelVersion.utf8.count <= 128 else {
                    throw LuttyError.message("Smart mask modelVersion is too long.")
                }
            }
            if let depthRange = config.depthRange {
                guard depthRange.isValid else {
                    throw LuttyError.message("Depth mask near/far bounds must be within 0...1 with near <= far, and falloff within 0...1.")
                }
            }
            if config.kind == .object {
                guard let objectTrack = config.objectTrack else {
                    throw LuttyError.message("An object smart mask requires objectTrack configuration.")
                }
                try objectTrack.validate()
            } else if config.objectTrack != nil {
                throw LuttyError.message("Only object smart masks can carry objectTrack configuration.")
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
        var cleanBlackProbe = old
        cleanBlackProbe.smartMask?.refinement.cleanBlack = newConfig.refinement.cleanBlack
        if cleanBlackProbe == new && oldConfig.refinement.cleanBlack != newConfig.refinement.cleanBlack {
            return "mask-clean-black.\(new.id.uuidString)"
        }
        var cleanWhiteProbe = old
        cleanWhiteProbe.smartMask?.refinement.cleanWhite = newConfig.refinement.cleanWhite
        if cleanWhiteProbe == new && oldConfig.refinement.cleanWhite != newConfig.refinement.cleanWhite {
            return "mask-clean-white.\(new.id.uuidString)"
        }
        var temporalProbe = old
        temporalProbe.smartMask?.refinement.temporalSmoothing = newConfig.refinement.temporalSmoothing
        if temporalProbe == new && oldConfig.refinement.temporalSmoothing != newConfig.refinement.temporalSmoothing {
            return "mask-temporal-smoothing.\(new.id.uuidString)"
        }
        var cutFadeProbe = old
        cutFadeProbe.smartMask?.refinement.cutFadeFrames = newConfig.refinement.cutFadeFrames
        if cutFadeProbe == new && oldConfig.refinement.cutFadeFrames != newConfig.refinement.cutFadeFrames {
            return "mask-cut-fade.\(new.id.uuidString)"
        }
        var depthRangeProbe = old
        depthRangeProbe.smartMask?.depthRange = newConfig.depthRange
        if depthRangeProbe == new && oldConfig.depthRange != newConfig.depthRange {
            return "mask-depth-range.\(new.id.uuidString)"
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
    public let origin: SmartMaskOrigin
    /// Optional tracked video matte pack; when present, `image(atEditedTime:timeline:)` resolves per-frame mattes.
    public let track: MaskTrackHandle?
    /// Optional shared 16-bit depth map for `SmartMaskKind.depth` masks so range slider drags never re-run ML.
    public let depthMap: DepthMap?
    /// Optional video source duration used with `TimelineTimeMap` when mapping edited timeline times to source times.
    public let sourceDuration: CMTime?

    public init(key: String, image: CGImage, instanceCount: Int, coverage: Double,
                frameTime: Double? = nil, isEmpty: Bool? = nil, modelID: String = "",
                origin: SmartMaskOrigin = .model,
                track: MaskTrackHandle? = nil,
                depthMap: DepthMap? = nil,
                sourceDuration: CMTime? = nil) {
        self.key = key
        self.image = image
        self.instanceCount = instanceCount
        self.coverage = coverage
        self.frameTime = frameTime
        self.isEmpty = isEmpty ?? (coverage <= 0 && (track?.frameCount ?? 0) == 0 && depthMap == nil)
        self.modelID = modelID
        self.origin = origin
        self.track = track
        self.depthMap = depthMap
        self.sourceDuration = sourceDuration
    }

    /// Resolves the raw matte image for a still or video frame, preferring exact decoded `sourceTime`.
    /// When `sourceTime` is explicitly non-numeric (e.g. `.invalid` on a timeline gap), returns `nil`.
    /// When `sourceTime` is `nil`, falls back to mapping `editedTime` through `TimelineTimeMap`.
    public func resolvedImage(
        atEditedTime editedTime: Double?,
        sourceTime: CMTime?,
        timeline: TimelineEdits
    ) -> (image: CGImage, cacheTag: String)? {
        guard let track else {
            if let sourceTime, !sourceTime.isNumeric {
                return nil
            }
            return isEmpty ? nil : (image, key)
        }
        guard let resolvedCMTime = resolvedSourceTime(atEditedTime: editedTime, sourceTime: sourceTime, timeline: timeline) else {
            // If neither sourceTime nor editedTime was supplied (e.g. thumbnail / static probe), fall back cleanly.
            if sourceTime == nil && editedTime == nil {
                if !isEmpty { return (image, key) }
                if let firstRecord = track.records.first,
                   let first = track.frameWithTag(atSourceTime: firstRecord.pts) {
                    return first
                }
                if let first = track.decodeFrame(at: 0) {
                    return (first, "\(track.key)#0")
                }
            }
            return nil
        }
        guard let matched = track.frameWithTag(atSourceTime: resolvedCMTime) else {
            return nil
        }
        return matched
    }

    /// Backwards-compatible overload forwarding with `sourceTime: nil`.
    public func resolvedImage(atEditedTime editedTime: Double?, timeline: TimelineEdits) -> (image: CGImage, cacheTag: String)? {
        resolvedImage(atEditedTime: editedTime, sourceTime: nil, timeline: timeline)
    }

    /// Resolves the rational source timestamp corresponding to `(editedTime, sourceTime)` on this matte.
    internal func resolvedSourceTime(
        atEditedTime editedTime: Double?,
        sourceTime: CMTime?,
        timeline: TimelineEdits
    ) -> CMTime? {
        if let sourceTime {
            guard sourceTime.isNumeric, TimelineTimeMath.isTimelineTime(sourceTime) else {
                return nil
            }
            return sourceTime
        }
        guard let editedTime, editedTime.isFinite else { return nil }
        if timeline.changesPlayback, let sourceDuration, sourceDuration.isNumeric, sourceDuration > .zero {
            let map = timeline.timeMap(sourceDuration: sourceDuration)
            let editedCM = CMTime(seconds: max(0, editedTime), preferredTimescale: 600_000)
            guard let sample = map.primarySample(atEditedTime: editedCM),
                  sample.kind != .gap,
                  TimelineTimeMath.isTimelineTime(sample.sourceTime) else {
                return nil
            }
            return sample.sourceTime
        }
        return CMTime(seconds: max(0, editedTime), preferredTimescale: 600_000)
    }

    /// Computes smooth `[0, 1]` fade-in / fade-out attenuation near tracked range boundaries / cuts.
    internal func cutFadeOpacity(
        atEditedTime editedTime: Double?,
        sourceTime: CMTime?,
        timeline: TimelineEdits,
        cutFadeFrames: Int
    ) -> Double {
        guard cutFadeFrames > 0, let track,
              let resolved = resolvedSourceTime(atEditedTime: editedTime, sourceTime: sourceTime, timeline: timeline) else {
            return 1.0
        }
        let t = resolved.seconds
        guard t.isFinite else { return 1.0 }
        let frameDur = max(1.0 / 240.0, track.nominalFrameDuration)
        let fadeSpan = Double(cutFadeFrames) * frameDur
        guard fadeSpan > 0 else { return 1.0 }
        let tolerance = max(1e-3, 1.5 * frameDur)
        guard let range = track.coverageRanges.first(where: { $0.contains(t, tolerance: tolerance) }) else {
            return 1.0
        }
        let clipEnd = (sourceDuration?.isNumeric == true && (sourceDuration?.seconds ?? 0) > 0)
            ? sourceDuration!.seconds : nil
        var factor = 1.0
        // Only fade at internal cut / track-start edges (skip t ≈ 0 clip start).
        if range.start > frameDur * 1.5 {
            let distStart = max(0.0, t - range.start)
            factor = min(factor, min(1.0, distStart / fadeSpan))
        }
        // Only fade at internal cut / track-end edges (skip clip end if known).
        let isClipEnd = clipEnd.map { range.end >= $0 - frameDur * 1.5 } ?? false
        if !isClipEnd {
            let distEnd = max(0.0, range.end - t)
            factor = min(factor, min(1.0, distEnd / fadeSpan))
        }
        return max(0.0, min(1.0, factor))
    }

    public static func == (lhs: SmartMatte, rhs: SmartMatte) -> Bool {
        lhs.key == rhs.key && lhs.origin == rhs.origin && lhs.track == rhs.track && lhs.depthMap == rhs.depthMap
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
    /// Includes prompted `.click` layers even before a style is chosen so "Select Object → click bee → pick B&W style"
    /// resolves and tracks immediately on click.
    public static func activeIdentities(in layers: [StyleLayerDecision]) -> [SmartMaskConfig.Identity] {
        var seen: Set<SmartMaskConfig.Identity> = []
        var result: [SmartMaskConfig.Identity] = []
        for layer in layers where layer.enabled && layer.mask == .smart {
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
            guard strength > 0, let config = layer.smartMask, config.kind.isSupported else { continue }
            let isPromptedClick = config.kind == .click && !config.prompts.isEmpty
            guard layer.hasActiveContent || isPromptedClick else { continue }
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

    /// Removes superseded matte identities that are no longer referenced by any active layer.
    public mutating func prune(keeping active: Set<SmartMaskConfig.Identity>) {
        entries.removeAll { !active.contains($0.id) }
    }

    /// Convenience pruning against the current style-layer stack.
    public mutating func prune(for layers: [StyleLayerDecision]) {
        prune(keeping: Set(Self.activeIdentities(in: layers)))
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

    /// Paints `area` itself red, where Ruby paints everything a mask leaves out.
    static func paint(_ area: CIImage, on image: CIImage) -> CIImage {
        apply(.ruby, mask: area.applyingFilter("CIColorInvert"), to: image)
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

// MARK: - Motion-Tracked Brush Data Model

/// One tracked similarity transform sample for a motion-tracked brush layer in normalized
/// `[0, 1]^2` bottom-left oriented source coordinates (matching `StyleMaskPoint`).
public struct BrushTrackKeyframe: Codable, Hashable, Sendable {
    public var sourceTime: Double
    /// Normalized translation delta `(dx, dy)` relative to `BrushMotionTrack.anchorBounds` center.
    public var tx: Double
    public var ty: Double
    /// Uniform scale multiplier relative to the anchor frame (`1.0` = unchanged).
    public var scale: Double
    /// Counter-clockwise rotation in radians relative to the anchor frame.
    public var rotation: Double
    /// Tracking confidence in `[0, 1]`.
    public var confidence: Double
    /// False during occlusion coasting where the brush should hide cleanly.
    public var visible: Bool

    public init(
        sourceTime: Double,
        tx: Double = 0,
        ty: Double = 0,
        scale: Double = 1,
        rotation: Double = 0,
        confidence: Double = 1,
        visible: Bool = true
    ) {
        self.sourceTime = sourceTime
        self.tx = tx
        self.ty = ty
        self.scale = scale
        self.rotation = rotation
        self.confidence = confidence
        self.visible = visible
    }
}

/// Parametric motion track attached to a brush layer (`StyleLayerDecision.brushTrack`).
/// Transforming vector brush strokes keeps 16-bit lossless resolution-independent rendering
/// across preview and 4K export with ~32 bytes per tracked frame.
public struct BrushMotionTrack: Codable, Hashable, Sendable {
    public struct TransformSample: Equatable, Hashable, Sendable {
        public let tx: Double
        public let ty: Double
        public let scale: Double
        public let rotation: Double
        public let confidence: Double
        public let visible: Bool

        public init(
            tx: Double = 0,
            ty: Double = 0,
            scale: Double = 1,
            rotation: Double = 0,
            confidence: Double = 1,
            visible: Bool = true
        ) {
            self.tx = tx
            self.ty = ty
            self.scale = scale
            self.rotation = rotation
            self.confidence = confidence
            self.visible = visible
        }

        /// `sqrt(|det(W)|)` for the similarity transform `W = S(scale) * R(rotation)`.
        public var radiusScale: Double {
            guard scale.isFinite else { return 1.0 }
            return max(1e-4, abs(scale))
        }

        /// Applies this similarity transform around `anchorCenter` in normalized bottom-left coordinates.
        /// `aspectRatio` (`width / height`) keeps rotated strokes circular on non-square frames.
        public func apply(
            to point: StyleMaskPoint,
            around anchorCenter: CGPoint,
            aspectRatio: Double = 1.0
        ) -> StyleMaskPoint {
            let safeAspect = (aspectRatio.isFinite && aspectRatio > 1e-4) ? aspectRatio : 1.0
            let dx = (point.x - Double(anchorCenter.x)) * safeAspect
            let dy = point.y - Double(anchorCenter.y)
            let s = (scale.isFinite && scale > 0) ? scale : 1.0
            let cosR = cos(rotation)
            let sinR = sin(rotation)
            let rx = (dx * cosR - dy * sinR) * s
            let ry = (dx * sinR + dy * cosR) * s
            return StyleMaskPoint(
                x: Double(anchorCenter.x) + rx / safeAspect + tx,
                y: Double(anchorCenter.y) + ry + ty
            )
        }
    }

    public var anchorTime: Double
    /// Normalized `[0, 1]^2` bottom-left bounding box of the strokes at `anchorTime`.
    public var anchorBounds: CGRect
    /// Keyframes sorted by ascending `sourceTime`.
    public var keyframes: [BrushTrackKeyframe]
    /// Continuous covered source-time spans (stopping cleanly at cuts).
    public var trackedRanges: [SmartMaskTimeRange]

    public init(
        anchorTime: Double,
        anchorBounds: CGRect,
        keyframes: [BrushTrackKeyframe] = [],
        trackedRanges: [SmartMaskTimeRange] = []
    ) {
        self.anchorTime = anchorTime
        self.anchorBounds = anchorBounds
        self.keyframes = keyframes.sorted { $0.sourceTime < $1.sourceTime }
        self.trackedRanges = trackedRanges
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(anchorTime)
        hasher.combine(Double(anchorBounds.origin.x))
        hasher.combine(Double(anchorBounds.origin.y))
        hasher.combine(Double(anchorBounds.size.width))
        hasher.combine(Double(anchorBounds.size.height))
        hasher.combine(keyframes)
        hasher.combine(trackedRanges)
    }

    /// Returns true if `sourceTime` lies inside any tracked range within `tolerance` seconds.
    public func covers(_ sourceTime: Double, tolerance: Double = 0.05) -> Bool {
        guard sourceTime.isFinite else { return false }
        if trackedRanges.isEmpty {
            guard let first = keyframes.first, let last = keyframes.last else { return false }
            return sourceTime >= first.sourceTime - tolerance && sourceTime <= last.sourceTime + tolerance
        }
        return trackedRanges.contains { $0.contains(sourceTime, tolerance: tolerance) }
    }

    /// Evaluates the interpolated similarity transform `W(sourceTime)`, or `nil` outside tracked coverage.
    public func transform(atSourceTime sourceTime: Double, tolerance: Double = 0.05) -> TransformSample? {
        guard sourceTime.isFinite, !keyframes.isEmpty else { return nil }
        guard covers(sourceTime, tolerance: tolerance) else { return nil }

        let sorted: [BrushTrackKeyframe]
        if isSortedByTime(keyframes) {
            sorted = keyframes
        } else {
            sorted = keyframes.sorted { $0.sourceTime < $1.sourceTime }
        }

        if sorted.count == 1 {
            let kf = sorted[0]
            guard abs(kf.sourceTime - sourceTime) <= tolerance else { return nil }
            return TransformSample(
                tx: kf.tx, ty: kf.ty, scale: kf.scale, rotation: kf.rotation,
                confidence: kf.confidence, visible: kf.visible
            )
        }

        // Binary search for first keyframe with `sourceTime >= target`.
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].sourceTime < sourceTime {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        if lo == 0 {
            let kf = sorted[0]
            guard abs(kf.sourceTime - sourceTime) <= tolerance else { return nil }
            return TransformSample(
                tx: kf.tx, ty: kf.ty, scale: kf.scale, rotation: kf.rotation,
                confidence: kf.confidence, visible: kf.visible
            )
        }
        if lo >= sorted.count {
            let kf = sorted[sorted.count - 1]
            guard abs(kf.sourceTime - sourceTime) <= tolerance else { return nil }
            return TransformSample(
                tx: kf.tx, ty: kf.ty, scale: kf.scale, rotation: kf.rotation,
                confidence: kf.confidence, visible: kf.visible
            )
        }

        let prev = sorted[lo - 1]
        let next = sorted[lo]
        let span = next.sourceTime - prev.sourceTime
        if span <= 1e-6 {
            return TransformSample(
                tx: next.tx, ty: next.ty, scale: next.scale, rotation: next.rotation,
                confidence: next.confidence, visible: next.visible
            )
        }
        let u = min(1.0, max(0.0, (sourceTime - prev.sourceTime) / span))
        if !prev.visible && !next.visible {
            return TransformSample(tx: prev.tx, ty: prev.ty, scale: prev.scale, rotation: prev.rotation,
                                   confidence: 0, visible: false)
        }
        if !prev.visible || !next.visible {
            let chosen = u < 0.5 ? prev : next
            return TransformSample(
                tx: chosen.tx, ty: chosen.ty, scale: chosen.scale, rotation: chosen.rotation,
                confidence: chosen.confidence, visible: chosen.visible
            )
        }
        let rotDelta = Self.shortestAngleDelta(from: prev.rotation, to: next.rotation)
        return TransformSample(
            tx: prev.tx + (next.tx - prev.tx) * u,
            ty: prev.ty + (next.ty - prev.ty) * u,
            scale: prev.scale + (next.scale - prev.scale) * u,
            rotation: prev.rotation + rotDelta * u,
            confidence: prev.confidence + (next.confidence - prev.confidence) * u,
            visible: true
        )
    }

    /// Transforms `strokes` to `sourceTime` using `W(sourceTime)`, scaling each stroke's radius by `sqrt(|det(W)|)`.
    /// Returns `strokes` unchanged if `keyframes` is empty (untracked fallback); returns `nil` outside tracked
    /// coverage or during invisible occlusion frames.
    public func transformedStrokes(
        _ strokes: [StyleBrushStroke],
        atSourceTime sourceTime: Double,
        aspectRatio: Double = 1.0
    ) -> [StyleBrushStroke]? {
        guard !keyframes.isEmpty else { return strokes }
        guard let sample = transform(atSourceTime: sourceTime), sample.visible else { return nil }
        let center = CGPoint(x: anchorBounds.midX, y: anchorBounds.midY)
        let rScale = sample.radiusScale
        return strokes.map { stroke in
            var copy = stroke
            copy.points = stroke.points.map { sample.apply(to: $0, around: center, aspectRatio: aspectRatio) }
            copy.radius = PictureAdjustments.clamp(stroke.radius * rScale, to: 1e-4...0.5)
            return copy
        }
    }

    private func isSortedByTime(_ list: [BrushTrackKeyframe]) -> Bool {
        guard list.count > 1 else { return true }
        for i in 1..<list.count where list[i].sourceTime < list[i - 1].sourceTime {
            return false
        }
        return true
    }

    private static func shortestAngleDelta(from a: Double, to b: Double) -> Double {
        var delta = (b - a).truncatingRemainder(dividingBy: 2.0 * .pi)
        if delta > .pi { delta -= 2.0 * .pi }
        if delta < -.pi { delta += 2.0 * .pi }
        return delta
    }
}
