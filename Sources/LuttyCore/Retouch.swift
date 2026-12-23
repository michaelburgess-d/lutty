import CoreImage
import Foundation

/// A circular correction on the oriented source, before picture geometry.
/// The centre and donor offset are fractions of width and height from the lower left.
/// The radius is a fraction of the long edge.
public struct RetouchSpot: Equatable, Codable, Identifiable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case heal, clone
    }

    public static let radiusRange: ClosedRange<Double> = 0.0015...0.075
    public static let maximumCount = 64

    public let id: UUID
    public var mode: Mode
    public var center: CGPoint
    public var radius: Double
    public var feather: Double
    public var opacity: Double
    public var sourceOffset: CGPoint
    public var start: Double?
    public var end: Double?

    public init(id: UUID = UUID(), mode: Mode = .heal, center: CGPoint, radius: Double,
                feather: Double = 0.4, opacity: Double = 1, sourceOffset: CGPoint,
                start: Double? = nil, end: Double? = nil) throws {
        self.id = id
        self.mode = mode
        self.center = center
        self.radius = radius
        self.feather = feather
        self.opacity = opacity
        self.sourceOffset = sourceOffset
        self.start = start
        self.end = end
        try validate()
    }

    public var isTimed: Bool { start != nil || end != nil }

    /// Whether this spot applies at `time` (nil for stills; seconds for video).
    /// Matches `RetouchOperation.isActive(at:)` half-open `[start, end)` semantics.
    public func isActive(at time: Double?) -> Bool {
        guard opacity > 0 else { return false }
        if start == nil && end == nil { return true }
        let cursor = (time?.isFinite == true) ? time! : 0
        return (start.map { cursor >= $0 } ?? true) && (end.map { cursor < $0 } ?? true)
    }

    /// Validate a new, edited or decoded record independently of the image.
    public func validate() throws {
        try Self.validatePlacement(center: center, radius: radius)
        guard (0...1).contains(feather), (0...1).contains(opacity) else {
            throw LuttyError.message("Retouch feather and opacity must be in 0...1.")
        }
        guard sourceOffset != .zero, Self.isInFrame(CGPoint(x: center.x + sourceOffset.x,
                                                             y: center.y + sourceOffset.y)) else {
            throw LuttyError.message("The retouch source centre must be inside the picture and distinct from the target.")
        }
        try RetouchOperation.validateTimeRange(start: start, end: end)
    }

    static func validatePlacement(center: CGPoint, radius: Double) throws {
        guard isInFrame(center) else {
            throw LuttyError.message("The retouch target centre must be inside the picture.")
        }
        guard radiusRange.contains(radius) else {
            throw LuttyError.message("Retouch radius must be in 0.0015...0.075 of the picture's long edge.")
        }
    }

    static func isInFrame(_ point: CGPoint) -> Bool {
        point.x.isFinite && point.y.isFinite && (0...1).contains(point.x) && (0...1).contains(point.y)
    }
}

// MARK: - Plan 14: Retouch Brushes, Patches, Sampling & Pointer Reducer

/// The tool family for continuous retouch strokes and polygon patches.
public enum RetouchToolKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case spotHeal
    case heal
    case clone
    case patch
    case dodge
    case burn
    case sponge
    case smooth
    case sharpen
    case blur
    case clarity
    case redEye

    public var title: String {
        switch self {
        case .spotHeal: "Spot Healing"
        case .heal: "Healing Brush"
        case .clone: "Clone Stamp"
        case .patch: "Patch Tool"
        case .dodge: "Dodge"
        case .burn: "Burn"
        case .sponge: "Sponge"
        case .smooth: "Smooth"
        case .sharpen: "Sharpen"
        case .blur: "Blur"
        case .clarity: "Clarity"
        case .redEye: "Red-Eye"
        }
    }

    public var cliName: String {
        switch self {
        case .spotHeal: "spot-heal"
        case .heal: "heal"
        case .clone: "clone"
        case .patch: "patch"
        case .dodge: "dodge"
        case .burn: "burn"
        case .sponge: "sponge"
        case .smooth: "smooth"
        case .sharpen: "sharpen"
        case .blur: "blur"
        case .clarity: "clarity"
        case .redEye: "red-eye"
        }
    }

    public init?(cliName: String) {
        switch cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "spot-heal", "spotheal": self = .spotHeal
        case "heal": self = .heal
        case "clone": self = .clone
        case "patch": self = .patch
        case "dodge": self = .dodge
        case "burn": self = .burn
        case "sponge": self = .sponge
        case "smooth": self = .smooth
        case "sharpen": self = .sharpen
        case "blur": self = .blur
        case "clarity": self = .clarity
        case "red-eye", "redeye": self = .redEye
        default: return nil
        }
    }

    /// True for tools that copy or adapt texture from a donor region.
    public var usesDonor: Bool {
        switch self {
        case .spotHeal, .heal, .clone, .patch: true
        case .dodge, .burn, .sponge, .smooth, .sharpen, .blur, .clarity, .redEye: false
        }
    }

    /// True for brush tools where the user picks a donor point (`⌥`-click or Right-click) before painting.
    public var requiresManualDonor: Bool {
        self == .heal || self == .clone
    }

    /// True for local adjustment/detail/red-eye brushes that paint directly without a donor.
    public var isDirectBrush: Bool { !usesDonor }

    /// True for tonal and detail brushes migrated to non-destructive Local Mask presets (`LocalMaskBrushPreset`)
    /// while retained here for full backward compatibility with saved retouch strokes.
    public var isMigratedTonalBrush: Bool {
        switch self {
        case .dodge, .burn, .sponge, .clarity, .sharpen, .blur: true
        case .spotHeal, .heal, .clone, .patch, .smooth, .redEye: false
        }
    }
}

/// Luminance band targeted by Dodge and Burn brushes.
public enum RetouchToneRange: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case shadows
    case midtones
    case highlights

    public var title: String { rawValue.capitalized }
}

/// Chroma polarity for the Sponge brush.
public enum RetouchSpongePolarity: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case saturate
    case desaturate

    public var title: String { rawValue.capitalized }
}

/// Direction of sampling for the freehand Patch tool.
public enum RetouchPatchMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case sourceToDestination
    case destinationToSource

    public var title: String {
        switch self {
        case .sourceToDestination: "Source → Destination"
        case .destinationToSource: "Destination → Source"
        }
    }

    public init?(cliName: String) {
        switch cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "source-to-dest", "source-to-destination", "sourcetodestination":
            self = .sourceToDestination
        case "dest-to-source", "destination-to-source", "destinationtosource":
            self = .destinationToSource
        default:
            return nil
        }
    }
}

/// Edge blending mode for Healing and Spot Healing strokes.
public enum RetouchBlendMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case normal
    case replace

    public var title: String { rawValue.capitalized }
}

/// One sample point along a continuous retouch stroke in oriented source-normalised coordinates (`0...1`).
public struct RetouchPoint: Equatable, Hashable, Codable, Sendable {
    public static let pressureRange: ClosedRange<Double> = 0...2

    public var x: Double
    public var y: Double
    public var pressure: Double

    public var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    public init(x: Double, y: Double, pressure: Double = 1.0) {
        self.x = x
        self.y = y
        self.pressure = pressure
    }

    public init(point: CGPoint, pressure: Double = 1.0) {
        self.x = Double(point.x)
        self.y = Double(point.y)
        self.pressure = pressure
    }

    private enum CodingKeys: String, CodingKey {
        case x, y, pressure
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        x = try container.decode(Double.self, forKey: .x)
        y = try container.decode(Double.self, forKey: .y)
        pressure = try container.decodeIfPresent(Double.self, forKey: .pressure) ?? 1.0
    }

    public func validate() throws {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            throw LuttyError.message("Retouch stroke points must be inside 0...1.")
        }
        guard pressure.isFinite, Self.pressureRange.contains(pressure) else {
            throw LuttyError.message("Retouch stroke point pressure must be in 0...2.")
        }
    }
}

/// Source transformation applied when sampling donor pixels for Clone Stamp or Healing strokes.
public struct RetouchSourceTransform: Equatable, Hashable, Codable, Sendable {
    public static let scaleRange: ClosedRange<Double> = 0.5...2.0
    public static let rotationRange: ClosedRange<Double> = -180...180
    public static let identity = RetouchSourceTransform()

    public var scale: Double
    public var rotationDegrees: Double
    public var flipHorizontal: Bool
    public var flipVertical: Bool

    public init(scale: Double = 1.0, rotationDegrees: Double = 0.0,
                flipHorizontal: Bool = false, flipVertical: Bool = false) {
        self.scale = scale
        self.rotationDegrees = rotationDegrees
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
    }

    public var isIdentity: Bool {
        scale == 1.0 && rotationDegrees == 0.0 && !flipHorizontal && !flipVertical
    }

    public func validate() throws {
        guard scale.isFinite, Self.scaleRange.contains(scale) else {
            throw LuttyError.message("Retouch source scale must be in 0.5...2.0.")
        }
        guard rotationDegrees.isFinite, Self.rotationRange.contains(rotationDegrees) else {
            throw LuttyError.message("Retouch source rotation must be in -180...180 degrees.")
        }
    }

    /// Maps a destination pixel coordinate to the corresponding donor pixel coordinate.
    /// A positive `scale` enlarges donor texture on the destination; positive `rotationDegrees` rotates it CCW.
    public func donorPixel(for destination: CGPoint, destinationOrigin: CGPoint, donorOrigin: CGPoint) -> CGPoint {
        let dx = Double(destination.x - destinationOrigin.x)
        let dy = Double(destination.y - destinationOrigin.y)
        let fx = flipHorizontal ? -dx : dx
        let fy = flipVertical ? -dy : dy
        let radians = -rotationDegrees * .pi / 180.0
        let c = cos(radians)
        let s = sin(radians)
        let rx = fx * c - fy * s
        let ry = fx * s + fy * c
        let invScale = 1.0 / scale
        return CGPoint(
            x: Double(donorOrigin.x) + rx * invScale,
            y: Double(donorOrigin.y) + ry * invScale
        )
    }

    /// Maps a normalised destination coordinate (`0...1`) to a normalised donor coordinate,
    /// preserving aspect ratio (`width / height`) under rotation.
    public func donorPoint(for destination: CGPoint, destinationOrigin: CGPoint, donorOrigin: CGPoint,
                           aspectRatio: Double = 1.0) -> CGPoint {
        let aspect = (aspectRatio.isFinite && aspectRatio > 0) ? aspectRatio : 1.0
        let dx = Double(destination.x - destinationOrigin.x) * aspect
        let dy = Double(destination.y - destinationOrigin.y)
        let fx = flipHorizontal ? -dx : dx
        let fy = flipVertical ? -dy : dy
        let radians = -rotationDegrees * .pi / 180.0
        let c = cos(radians)
        let s = sin(radians)
        let rx = fx * c - fy * s
        let ry = fx * s + fy * c
        let invScale = 1.0 / scale
        return CGPoint(
            x: Double(donorOrigin.x) + (rx * invScale) / aspect,
            y: Double(donorOrigin.y) + ry * invScale
        )
    }

    /// Affine transform taking donor pixel coordinates into destination pixel coordinates for Core Image sampling.
    public func donorToDestinationPixelTransform(destinationOrigin: CGPoint, donorOrigin: CGPoint) -> CGAffineTransform {
        let radians = CGFloat(rotationDegrees * .pi / 180.0)
        let sx = CGFloat(flipHorizontal ? -scale : scale)
        let sy = CGFloat(flipVertical ? -scale : scale)
        var t = CGAffineTransform.identity
        t = t.translatedBy(x: destinationOrigin.x, y: destinationOrigin.y)
        t = t.scaledBy(x: flipHorizontal ? -1 : 1, y: flipVertical ? -1 : 1)
        t = t.rotated(by: radians)
        t = t.scaledBy(x: abs(sx), y: abs(sy))
        t = t.translatedBy(x: -donorOrigin.x, y: -donorOrigin.y)
        return t
    }
}

/// A continuous retouch brush stroke in oriented source coordinates (`0...1`), before picture geometry.
public struct RetouchStroke: Equatable, Codable, Identifiable, Sendable {
    public static let radiusRange: ClosedRange<Double> = 0.0015...0.25
    public static let spacingRange: ClosedRange<Double> = 0.05...1.0
    public static let maximumPointCount = 2_048

    public let id: UUID
    public var tool: RetouchToolKind
    public var points: [RetouchPoint]
    public var radius: Double
    public var hardness: Double
    public var spacing: Double
    public var opacity: Double
    public var flow: Double
    public var aligned: Bool
    public var blendMode: RetouchBlendMode
    public var sourceOrigin: CGPoint?
    public var sourceOffset: CGPoint?
    public var sourceScale: Double
    public var sourceRotation: Double
    public var flipHorizontal: Bool
    public var flipVertical: Bool
    public var toneRange: RetouchToneRange
    public var polarity: RetouchSpongePolarity
    public var strength: Double
    public var protectTones: Bool
    public var visible: Bool
    public var start: Double?
    public var end: Double?

    public var sourceTransform: RetouchSourceTransform {
        RetouchSourceTransform(
            scale: sourceScale,
            rotationDegrees: sourceRotation,
            flipHorizontal: flipHorizontal,
            flipVertical: flipVertical
        )
    }

    public init(
        id: UUID = UUID(),
        tool: RetouchToolKind,
        points: [RetouchPoint],
        radius: Double = 0.025,
        hardness: Double = 0.6,
        spacing: Double = 0.15,
        opacity: Double = 1.0,
        flow: Double = 1.0,
        aligned: Bool = true,
        blendMode: RetouchBlendMode = .normal,
        sourceOrigin: CGPoint? = nil,
        sourceOffset: CGPoint? = nil,
        sourceScale: Double = 1.0,
        sourceRotation: Double = 0.0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        toneRange: RetouchToneRange = .midtones,
        polarity: RetouchSpongePolarity = .saturate,
        strength: Double = 0.5,
        protectTones: Bool = true,
        visible: Bool = true,
        start: Double? = nil,
        end: Double? = nil
    ) throws {
        self.id = id
        self.tool = tool
        self.points = points
        self.radius = radius
        self.hardness = hardness
        self.spacing = spacing
        self.opacity = opacity
        self.flow = flow
        self.aligned = aligned
        self.blendMode = blendMode
        self.sourceOrigin = sourceOrigin
        if let sourceOffset {
            self.sourceOffset = sourceOffset
        } else if let sourceOrigin, let first = points.first {
            self.sourceOffset = CGPoint(x: Double(sourceOrigin.x) - first.x, y: Double(sourceOrigin.y) - first.y)
        } else {
            self.sourceOffset = nil
        }
        self.sourceScale = sourceScale
        self.sourceRotation = sourceRotation
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.toneRange = toneRange
        self.polarity = polarity
        self.strength = strength
        self.protectTones = protectTones
        self.visible = visible
        self.start = start
        self.end = end
        try validate()
    }

    /// Unchecked draft builder for live interactive dragging before mouse-up validation.
    internal init(
        uncheckedID id: UUID = UUID(),
        tool: RetouchToolKind,
        points: [RetouchPoint],
        radius: Double,
        hardness: Double,
        spacing: Double,
        opacity: Double,
        flow: Double,
        aligned: Bool,
        blendMode: RetouchBlendMode,
        sourceOrigin: CGPoint?,
        sourceOffset: CGPoint?,
        sourceScale: Double,
        sourceRotation: Double,
        flipHorizontal: Bool,
        flipVertical: Bool,
        toneRange: RetouchToneRange,
        polarity: RetouchSpongePolarity,
        strength: Double,
        protectTones: Bool,
        visible: Bool,
        start: Double?,
        end: Double?
    ) {
        self.id = id
        self.tool = tool
        self.points = points
        self.radius = radius
        self.hardness = hardness
        self.spacing = spacing
        self.opacity = opacity
        self.flow = flow
        self.aligned = aligned
        self.blendMode = blendMode
        self.sourceOrigin = sourceOrigin
        self.sourceOffset = sourceOffset
        self.sourceScale = sourceScale
        self.sourceRotation = sourceRotation
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.toneRange = toneRange
        self.polarity = polarity
        self.strength = strength
        self.protectTones = protectTones
        self.visible = visible
        self.start = start
        self.end = end
    }

    public func validate() throws {
        guard tool != .patch else {
            throw LuttyError.message("Patch operations must be stored as a RetouchPatch.")
        }
        guard !points.isEmpty, points.count <= Self.maximumPointCount else {
            throw LuttyError.message("A retouch stroke needs between 1 and \(Self.maximumPointCount) points.")
        }
        for point in points { try point.validate() }
        guard radius.isFinite, Self.radiusRange.contains(radius) else {
            throw LuttyError.message("Retouch brush radius must be in \(Self.radiusRange.lowerBound)...\(Self.radiusRange.upperBound).")
        }
        guard hardness.isFinite, (0...1).contains(hardness) else {
            throw LuttyError.message("Retouch brush hardness must be in 0...1.")
        }
        guard spacing.isFinite, Self.spacingRange.contains(spacing) else {
            throw LuttyError.message("Retouch brush spacing must be in 0.05...1.0.")
        }
        guard opacity.isFinite, (0...1).contains(opacity), flow.isFinite, (0...1).contains(flow) else {
            throw LuttyError.message("Retouch brush opacity and flow must be in 0...1.")
        }
        guard strength.isFinite, (0...1).contains(strength) else {
            throw LuttyError.message("Retouch brush strength must be in 0...1.")
        }
        try sourceTransform.validate()
        if let sourceOrigin {
            guard sourceOrigin.x.isFinite, sourceOrigin.y.isFinite,
                  (-1...2).contains(sourceOrigin.x), (-1...2).contains(sourceOrigin.y) else {
                throw LuttyError.message("The retouch donor origin must be finite and within -1...2.")
            }
        }
        if let sourceOffset {
            guard sourceOffset.x.isFinite, sourceOffset.y.isFinite, sourceOffset != .zero,
                  (-1...1).contains(sourceOffset.x), (-1...1).contains(sourceOffset.y) else {
                throw LuttyError.message("The retouch donor offset must be finite, non-zero, and within -1...1.")
            }
        } else if tool.requiresManualDonor {
            throw LuttyError.message("\(tool.title) requires a donor sample point.")
        }
        try RetouchOperation.validateTimeRange(start: start, end: end)
    }
}

/// A freehand closed-polygon Patch retouch operation in oriented source coordinates (`0...1`).
public struct RetouchPatch: Equatable, Codable, Identifiable, Sendable {
    public static let maximumVertexCount = 512

    public let id: UUID
    public var contour: [CGPoint]
    public var sourceOffset: CGPoint
    public var mode: RetouchPatchMode
    public var feather: Double
    public var opacity: Double
    public var visible: Bool
    public var start: Double?
    public var end: Double?

    public init(
        id: UUID = UUID(),
        contour: [CGPoint],
        sourceOffset: CGPoint,
        mode: RetouchPatchMode = .sourceToDestination,
        feather: Double = 0.15,
        opacity: Double = 1.0,
        visible: Bool = true,
        start: Double? = nil,
        end: Double? = nil
    ) throws {
        self.id = id
        self.contour = contour
        self.sourceOffset = sourceOffset
        self.mode = mode
        self.feather = feather
        self.opacity = opacity
        self.visible = visible
        self.start = start
        self.end = end
        try validate()
    }

    public var centroid: CGPoint {
        guard !contour.isEmpty else { return .zero }
        let count = Double(contour.count)
        let sx = contour.reduce(0.0) { $0 + Double($1.x) }
        let sy = contour.reduce(0.0) { $0 + Double($1.y) }
        return CGPoint(x: sx / count, y: sy / count)
    }

    /// Absolute polygon area in normalized `[0, 1]^2` units via the shoelace formula.
    public var normalizedArea: Double {
        guard contour.count >= 3 else { return 0 }
        var sum = 0.0
        for i in contour.indices {
            let a = contour[i]
            let b = contour[(i + 1) % contour.count]
            sum += Double(a.x) * Double(b.y) - Double(b.x) * Double(a.y)
        }
        return abs(sum) * 0.5
    }

    public func validate() throws {
        guard contour.count >= 3, contour.count <= Self.maximumVertexCount else {
            throw LuttyError.message("A retouch patch contour needs between 3 and \(Self.maximumVertexCount) vertices.")
        }
        for vertex in contour {
            guard RetouchSpot.isInFrame(vertex) else {
                throw LuttyError.message("Retouch patch contour vertices must be inside 0...1.")
            }
        }
        guard normalizedArea >= 1e-6 else {
            throw LuttyError.message("Retouch patch contour must enclose a non-degenerate area.")
        }
        guard sourceOffset.x.isFinite, sourceOffset.y.isFinite, sourceOffset != .zero,
              (-1...1).contains(sourceOffset.x), (-1...1).contains(sourceOffset.y) else {
            throw LuttyError.message("Retouch patch source offset must be finite, non-zero, and within -1...1.")
        }
        let shifted = CGPoint(x: centroid.x + sourceOffset.x, y: centroid.y + sourceOffset.y)
        guard RetouchSpot.isInFrame(shifted) else {
            throw LuttyError.message("Retouch patch shifted region must lie inside the picture.")
        }
        guard feather.isFinite, (0...1).contains(feather), opacity.isFinite, (0...1).contains(opacity) else {
            throw LuttyError.message("Retouch patch feather and opacity must be in 0...1.")
        }
        try RetouchOperation.validateTimeRange(start: start, end: end)
    }
}

/// Unified retouch operation supporting legacy circular spots, continuous brush strokes, and polygon patches.
public enum RetouchOperation: Equatable, Codable, Identifiable, Sendable {
    public static let maximumCount = 128

    case spot(RetouchSpot)
    case stroke(RetouchStroke)
    case patch(RetouchPatch)

    public var id: UUID {
        switch self {
        case .spot(let spot): spot.id
        case .stroke(let stroke): stroke.id
        case .patch(let patch): patch.id
        }
    }

    public var tool: RetouchToolKind {
        switch self {
        case .spot(let spot): spot.mode == .heal ? .heal : .clone
        case .stroke(let stroke): stroke.tool
        case .patch: .patch
        }
    }

    public var visible: Bool {
        get {
            switch self {
            case .spot(let spot): spot.opacity > 0
            case .stroke(let stroke): stroke.visible
            case .patch(let patch): patch.visible
            }
        }
        set {
            switch self {
            case .spot(var spot):
                if !newValue { spot.opacity = 0 } else if spot.opacity == 0 { spot.opacity = 1 }
                self = .spot(spot)
            case .stroke(var stroke):
                stroke.visible = newValue
                self = .stroke(stroke)
            case .patch(var patch):
                patch.visible = newValue
                self = .patch(patch)
            }
        }
    }

    public var opacity: Double {
        get {
            switch self {
            case .spot(let spot): spot.opacity
            case .stroke(let stroke): stroke.opacity
            case .patch(let patch): patch.opacity
            }
        }
        set {
            switch self {
            case .spot(var spot):
                spot.opacity = newValue
                self = .spot(spot)
            case .stroke(var stroke):
                stroke.opacity = newValue
                self = .stroke(stroke)
            case .patch(var patch):
                patch.opacity = newValue
                self = .patch(patch)
            }
        }
    }

    public var start: Double? {
        get {
            switch self {
            case .spot(let spot): spot.start
            case .stroke(let stroke): stroke.start
            case .patch(let patch): patch.start
            }
        }
        set {
            switch self {
            case .spot(var spot):
                spot.start = newValue
                self = .spot(spot)
            case .stroke(var stroke):
                stroke.start = newValue
                self = .stroke(stroke)
            case .patch(var patch):
                patch.start = newValue
                self = .patch(patch)
            }
        }
    }

    public var end: Double? {
        get {
            switch self {
            case .spot(let spot): spot.end
            case .stroke(let stroke): stroke.end
            case .patch(let patch): patch.end
            }
        }
        set {
            switch self {
            case .spot(var spot):
                spot.end = newValue
                self = .spot(spot)
            case .stroke(var stroke):
                stroke.end = newValue
                self = .stroke(stroke)
            case .patch(var patch):
                patch.end = newValue
                self = .patch(patch)
            }
        }
    }

    public var isTimed: Bool { start != nil || end != nil }

    /// Whether this operation applies at `time` (nil for stills; seconds for video).
    /// Matches `TextOverlay.isVisible(at:)` half-open `[start, end)` semantics.
    public func isActive(at time: Double?) -> Bool {
        guard visible, opacity > 0 else { return false }
        if start == nil && end == nil { return true }
        let cursor = (time?.isFinite == true) ? time! : 0
        return (start.map { cursor >= $0 } ?? true) && (end.map { cursor < $0 } ?? true)
    }

    public func validate() throws {
        switch self {
        case .spot(let spot): try spot.validate()
        case .stroke(let stroke): try stroke.validate()
        case .patch(let patch): try patch.validate()
        }
    }

    public static func validateList(_ operations: [RetouchOperation]) throws {
        guard operations.count <= maximumCount, Set(operations.map(\.id)).count == operations.count else {
            throw LuttyError.message("A media item can hold at most \(maximumCount) distinct retouch operations.")
        }
        for operation in operations { try operation.validate() }
    }

    public static func validateTimeRange(start: Double?, end: Double?) throws {
        if let start {
            guard start.isFinite, start >= 0 else {
                throw LuttyError.message("Retouch start time must be finite and non-negative.")
            }
        }
        if let end {
            guard end.isFinite, end > (start ?? 0) else {
                throw LuttyError.message("Retouch end time must be finite and greater than start time.")
            }
        }
    }
}

// MARK: - Aligned / Unaligned Donor Sampling & Interactive Pointer Reducer

/// Tracks Photoshop-style Aligned vs Unaligned donor offsets and source transforms across strokes.
public struct RetouchAlignedSampling: Equatable, Sendable {
    public var donorOrigin: CGPoint?
    public var aligned: Bool
    public var lockedOffset: CGPoint?
    public var transform: RetouchSourceTransform

    public init(donorOrigin: CGPoint? = nil, aligned: Bool = true,
                lockedOffset: CGPoint? = nil, transform: RetouchSourceTransform = .identity) {
        self.donorOrigin = donorOrigin
        self.aligned = aligned
        self.lockedOffset = lockedOffset
        self.transform = transform
    }

    /// Sets the active donor sample point (`⌥`-click or Right-click) and unlocks any prior aligned offset.
    public mutating func pickDonor(_ point: CGPoint) {
        donorOrigin = Self.clamped(point)
        lockedOffset = nil
    }

    /// Clears any locked alignment offset while keeping the picked donor point.
    public mutating func resetAlignment() {
        lockedOffset = nil
    }

    /// Begins a stroke at `destinationStart`, returning the stroke's effective `(sourceOrigin, sourceOffset)`.
    /// In Aligned mode, locks `donor - destinationStart` on the first stroke and reuses that offset on subsequent strokes.
    /// In Unaligned mode, resets back to `donorOrigin` on every new stroke.
    public mutating func beginStroke(at destinationStart: CGPoint) -> (sourceOrigin: CGPoint, sourceOffset: CGPoint)? {
        guard let donor = donorOrigin else { return nil }
        let start = Self.clamped(destinationStart)
        if aligned {
            if let locked = lockedOffset {
                let effectiveOrigin = CGPoint(x: start.x + locked.x, y: start.y + locked.y)
                return (effectiveOrigin, locked)
            }
            let offset = CGPoint(x: donor.x - start.x, y: donor.y - start.y)
            guard offset != .zero else { return nil }
            lockedOffset = offset
            return (donor, offset)
        } else {
            let offset = CGPoint(x: donor.x - start.x, y: donor.y - start.y)
            guard offset != .zero else { return nil }
            return (donor, offset)
        }
    }

    /// Returns the synchronized live donor crosshair coordinate for a given destination cursor position.
    public func liveDonorPoint(for destination: CGPoint, strokeStart: CGPoint?, aspectRatio: Double = 1.0) -> CGPoint? {
        guard let donor = donorOrigin else { return nil }
        if let strokeStart {
            let effectiveOrigin: CGPoint
            if aligned, let locked = lockedOffset {
                effectiveOrigin = CGPoint(x: strokeStart.x + locked.x, y: strokeStart.y + locked.y)
            } else {
                effectiveOrigin = donor
            }
            return transform.donorPoint(
                for: destination,
                destinationOrigin: strokeStart,
                donorOrigin: effectiveOrigin,
                aspectRatio: aspectRatio
            )
        }
        if aligned, let locked = lockedOffset {
            return CGPoint(x: destination.x + locked.x, y: destination.y + locked.y)
        }
        return donor
    }

    fileprivate static func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x.isFinite ? point.x : 0.5)),
                y: min(1, max(0, point.y.isFinite ? point.y : 0.5)))
    }
}

/// Active brush/patch tool configuration shared between the pointer reducer and UI controls.
public struct RetouchBrushConfiguration: Equatable, Sendable {
    public var tool: RetouchToolKind
    public var radius: Double
    public var hardness: Double
    public var spacing: Double
    public var opacity: Double
    public var flow: Double
    public var blendMode: RetouchBlendMode
    public var toneRange: RetouchToneRange
    public var polarity: RetouchSpongePolarity
    public var strength: Double
    public var protectTones: Bool
    public var patchMode: RetouchPatchMode
    public var patchFeather: Double
    public var start: Double?
    public var end: Double?

    public init(
        tool: RetouchToolKind = .spotHeal,
        radius: Double = 0.025,
        hardness: Double = 0.6,
        spacing: Double = 0.15,
        opacity: Double = 1.0,
        flow: Double = 1.0,
        blendMode: RetouchBlendMode = .normal,
        toneRange: RetouchToneRange = .midtones,
        polarity: RetouchSpongePolarity = .saturate,
        strength: Double = 0.5,
        protectTones: Bool = true,
        patchMode: RetouchPatchMode = .sourceToDestination,
        patchFeather: Double = 0.15,
        start: Double? = nil,
        end: Double? = nil
    ) {
        self.tool = tool
        self.radius = radius
        self.hardness = hardness
        self.spacing = spacing
        self.opacity = opacity
        self.flow = flow
        self.blendMode = blendMode
        self.toneRange = toneRange
        self.polarity = polarity
        self.strength = strength
        self.protectTones = protectTones
        self.patchMode = patchMode
        self.patchFeather = patchFeather
        self.start = start
        self.end = end
    }
}

public enum RetouchPointerButton: String, Equatable, Sendable {
    case left
    case right
}

public struct RetouchPointerModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let option = Self(rawValue: 1 << 0)
    public static let shift = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
}

public enum RetouchPointerEvent: Equatable, Sendable {
    case mouseDown(point: CGPoint, button: RetouchPointerButton, modifiers: RetouchPointerModifiers = [], pressure: Double = 1.0)
    case mouseDragged(point: CGPoint, pressure: Double = 1.0)
    case mouseUp(point: CGPoint, pressure: Double = 1.0)
    case mouseMoved(point: CGPoint)
    case cancel
}

public enum RetouchPointerEffect: Equatable, Sendable {
    case none
    case pickedDonor(CGPoint)
    case missingDonorPrompt
    case sameAsDonorPrompt
    case updatedDraft
    case committed(RetouchOperation)
    case cancelled
}

public struct RetouchPointerState: Equatable, Sendable {
    public var config: RetouchBrushConfiguration
    public var sampling: RetouchAlignedSampling
    public var hoverPoint: CGPoint?
    public var activeStroke: RetouchStroke?
    public var activePatchContour: [CGPoint]?
    public var patchDragStart: CGPoint?
    public var activePatchOffset: CGPoint?
    public var needsDonorPrompt: Bool

    public var activeDonorSource: CGPoint? { sampling.donorOrigin }

    public init(config: RetouchBrushConfiguration = RetouchBrushConfiguration(),
                sampling: RetouchAlignedSampling = RetouchAlignedSampling()) {
        self.config = config
        self.sampling = sampling
        self.hoverPoint = nil
        self.activeStroke = nil
        self.activePatchContour = nil
        self.patchDragStart = nil
        self.activePatchOffset = nil
        self.needsDonorPrompt = false
    }

    public func synchronizedDonorPoint(aspectRatio: Double = 1.0) -> CGPoint? {
        guard config.tool.requiresManualDonor else { return nil }
        if let stroke = activeStroke, let first = stroke.points.first, let last = stroke.points.last {
            return sampling.liveDonorPoint(for: last.cgPoint, strokeStart: first.cgPoint, aspectRatio: aspectRatio)
        }
        guard let hoverPoint else { return activeDonorSource }
        return sampling.liveDonorPoint(for: hoverPoint, strokeStart: nil, aspectRatio: aspectRatio)
    }
}

/// Pure-Swift Photoshop retouch pointer interaction state machine shared by `LuttyCoreTests` and `RetouchCanvas`.
public enum RetouchPointerReducer {
    @discardableResult
    public static func reduce(state: inout RetouchPointerState, event: RetouchPointerEvent) -> RetouchPointerEffect {
        switch event {
        case .mouseMoved(let point):
            state.hoverPoint = RetouchAlignedSampling.clamped(point)
            return .none

        case .cancel:
            let hadDraft = state.activeStroke != nil || state.activePatchContour != nil || state.patchDragStart != nil
            state.activeStroke = nil
            state.activePatchContour = nil
            state.patchDragStart = nil
            state.activePatchOffset = nil
            state.needsDonorPrompt = false
            return hadDraft ? .cancelled : .none

        case .mouseDown(let rawPoint, let button, let modifiers, let rawPressure):
            let point = RetouchAlignedSampling.clamped(rawPoint)
            let pressure = min(2.0, max(0.0, rawPressure.isFinite ? rawPressure : 1.0))
            state.hoverPoint = point

            // Right-click or Option+Left-click picks the donor source strictly on manual-donor tools (.heal, .clone).
            if button == .right || (button == .left && modifiers.contains(.option)) {
                if state.config.tool.requiresManualDonor {
                    state.sampling.pickDonor(point)
                    state.activeStroke = nil
                    state.needsDonorPrompt = false
                    return .pickedDonor(point)
                }
                return .none
            }

            if state.config.tool == .patch {
                if state.activePatchContour == nil {
                    state.activePatchContour = [point]
                    state.patchDragStart = nil
                    state.activePatchOffset = nil
                    return .updatedDraft
                } else {
                    state.patchDragStart = point
                    state.activePatchOffset = .zero
                    return .updatedDraft
                }
            }

            var strokeSourceOrigin: CGPoint? = nil
            var strokeSourceOffset: CGPoint? = nil
            if state.config.tool.requiresManualDonor {
                guard state.sampling.donorOrigin != nil else {
                    state.needsDonorPrompt = true
                    return .missingDonorPrompt
                }
                guard let pair = state.sampling.beginStroke(at: point) else {
                    state.needsDonorPrompt = false
                    return .sameAsDonorPrompt
                }
                strokeSourceOrigin = pair.sourceOrigin
                strokeSourceOffset = pair.sourceOffset
            }

            state.needsDonorPrompt = false
            state.activeStroke = RetouchStroke(
                uncheckedID: UUID(),
                tool: state.config.tool,
                points: [RetouchPoint(point: point, pressure: pressure)],
                radius: state.config.radius,
                hardness: state.config.hardness,
                spacing: state.config.spacing,
                opacity: state.config.opacity,
                flow: state.config.flow,
                aligned: state.sampling.aligned,
                blendMode: state.config.blendMode,
                sourceOrigin: strokeSourceOrigin,
                sourceOffset: strokeSourceOffset,
                sourceScale: state.sampling.transform.scale,
                sourceRotation: state.sampling.transform.rotationDegrees,
                flipHorizontal: state.sampling.transform.flipHorizontal,
                flipVertical: state.sampling.transform.flipVertical,
                toneRange: state.config.toneRange,
                polarity: state.config.polarity,
                strength: state.config.strength,
                protectTones: state.config.protectTones,
                visible: true,
                start: state.config.start,
                end: state.config.end
            )
            return .updatedDraft

        case .mouseDragged(let rawPoint, let rawPressure):
            let point = RetouchAlignedSampling.clamped(rawPoint)
            let pressure = min(2.0, max(0.0, rawPressure.isFinite ? rawPressure : 1.0))
            state.hoverPoint = point

            if var stroke = state.activeStroke {
                if stroke.points.count < RetouchStroke.maximumPointCount,
                   let last = stroke.points.last,
                   hypot(Double(point.x) - last.x, Double(point.y) - last.y) >= 1e-4 {
                    stroke.points.append(RetouchPoint(point: point, pressure: pressure))
                    state.activeStroke = stroke
                }
                return .updatedDraft
            }
            if state.config.tool == .patch {
                if let dragStart = state.patchDragStart {
                    state.activePatchOffset = CGPoint(x: point.x - dragStart.x, y: point.y - dragStart.y)
                    return .updatedDraft
                }
                if var contour = state.activePatchContour {
                    if contour.count < RetouchPatch.maximumVertexCount,
                       let last = contour.last,
                       hypot(Double(point.x - last.x), Double(point.y - last.y)) >= 0.002 {
                        contour.append(point)
                        state.activePatchContour = contour
                    }
                    return .updatedDraft
                }
            }
            return .none

        case .mouseUp(let rawPoint, let rawPressure):
            let point = RetouchAlignedSampling.clamped(rawPoint)
            let pressure = min(2.0, max(0.0, rawPressure.isFinite ? rawPressure : 1.0))
            state.hoverPoint = point

            if var stroke = state.activeStroke {
                if stroke.points.count < RetouchStroke.maximumPointCount,
                   let last = stroke.points.last,
                   hypot(Double(point.x) - last.x, Double(point.y) - last.y) >= 1e-4 {
                    stroke.points.append(RetouchPoint(point: point, pressure: pressure))
                }
                state.activeStroke = nil
                guard (try? stroke.validate()) != nil else { return .cancelled }
                return .committed(.stroke(stroke))
            }

            if state.config.tool == .patch {
                if let dragStart = state.patchDragStart, let contour = state.activePatchContour {
                    let offset = CGPoint(x: point.x - dragStart.x, y: point.y - dragStart.y)
                    state.activePatchContour = nil
                    state.patchDragStart = nil
                    state.activePatchOffset = nil
                    guard let patch = try? RetouchPatch(
                        contour: contour,
                        sourceOffset: offset,
                        mode: state.config.patchMode,
                        feather: state.config.patchFeather,
                        opacity: state.config.opacity,
                        visible: true,
                        start: state.config.start,
                        end: state.config.end
                    ) else {
                        return .cancelled
                    }
                    return .committed(.patch(patch))
                }
                if var contour = state.activePatchContour {
                    if contour.count < RetouchPatch.maximumVertexCount,
                       let last = contour.last,
                       hypot(Double(point.x - last.x), Double(point.y - last.y)) >= 0.002 {
                        contour.append(point)
                        state.activePatchContour = contour
                    }
                    if contour.count < 3 {
                        state.activePatchContour = nil
                        return .cancelled
                    }
                    return .updatedDraft
                }
            }
            return .none
        }
    }
}

public extension GradeEngine {
    /// Check the record and the donor footprint at this image's resolution.
    /// Call when committing a manual donor or an offset suggested by the search.
    func validateRetouchDonor(_ spot: RetouchSpot, in image: CIImage) throws {
        try spot.validate()
        guard let region = RetouchRegion(spot: spot, extent: image.extent) else {
            throw LuttyError.message("The retouch source must fit inside the picture and cover at least a pixel.")
        }
        if image.isOpaque { return }
        guard let check = RetouchKernels.donorOpacity(in: image, region: region) else {
            throw LuttyError.message("Could not check the retouch source.")
        }
        var pixel = SIMD4<Float>.zero
        withUnsafeMutableBytes(of: &pixel) { buffer in
            context.render(check, toBitmap: buffer.baseAddress!, rowBytes: buffer.count,
                           bounds: check.extent, format: .RGBAf, colorSpace: nil)
        }
        guard pixel.x == 1 else {
            throw LuttyError.message("The retouch source contains transparent pixels.")
        }
    }

    /// Fill spots in array order. All donor pixels and ring tones come from the original source.
    func retouched(_ image: CIImage, spots: [RetouchSpot]) -> CIImage {
        retouched(image, spots: spots, operations: [], at: nil)
    }

    /// Fill legacy circular spots followed by continuous strokes, patches, and timed operations.
    func retouched(_ image: CIImage, spots: [RetouchSpot], operations: [RetouchOperation] = [],
                   at time: Double? = nil) -> CIImage {
        var result = image
        var applied = false
        for spot in spots.prefix(RetouchSpot.maximumCount) where spot.opacity > 0 && spot.isActive(at: time) {
            guard let region = RetouchRegion(spot: spot, extent: image.extent),
                  let patch = RetouchKernels.patch(in: image, spot: spot, region: region) else { continue }
            result = patch.composited(over: result)
            applied = true
        }
        if applied {
            result = image.isOpaque
                ? result.cropped(to: image.extent)
                : (RetouchKernels.restoreAlpha?.apply(extent: image.extent, arguments: [result, image]) ?? image)
        }
        guard !operations.isEmpty, RetouchRegion.supports(image.extent) else { return result }
        return applyRetouchOperations(operations, to: result, avoidingSpots: spots, at: time, originalAlphaSource: image)
    }

    /// Applies only `operations` onto `image` while preserving `avoidingSpots` for automatic donor search
    /// (used by `RetouchBakeCache.renderWithActiveOperation` so baked spots are never double-applied).
    internal func applyRetouchOperations(
        _ operations: [RetouchOperation],
        to image: CIImage,
        avoidingSpots: [RetouchSpot],
        at time: Double? = nil,
        originalAlphaSource: CIImage? = nil
    ) -> CIImage {
        guard !operations.isEmpty, RetouchRegion.supports(image.extent) else { return image }
        var result = image
        var appliedOp = false
        for operation in operations.prefix(RetouchOperation.maximumCount) where operation.isActive(at: time) {
            if let next = RetouchBrushEngine.apply(operation, to: result, engine: self, avoidingSpots: avoidingSpots) {
                result = next
                appliedOp = true
            }
        }
        guard appliedOp else { return result }
        let alphaRef = originalAlphaSource ?? image
        if alphaRef.isOpaque { return result.cropped(to: image.extent) }
        return RetouchKernels.restoreAlpha?.apply(extent: image.extent, arguments: [result, alphaRef]) ?? result
    }
}

struct RetouchRegion {
    let center: CGPoint
    let radius: CGFloat
    let offset: CGPoint
    let donor: CGPoint
    let donorRadius: CGFloat
    let donorBounds: CGRect
    let patchBounds: CGRect

    var ringRadius: CGFloat { Self.ringRadius(for: radius) }

    init?(spot: RetouchSpot, extent: CGRect) {
        guard Self.supports(extent), (try? spot.validate()) != nil else { return nil }
        let center = Self.pixelPoint(spot.center, in: extent)
        let radius = spot.radius * max(extent.width, extent.height)
        let offset = CGPoint(x: (spot.sourceOffset.x * extent.width).rounded(),
                             y: (spot.sourceOffset.y * extent.height).rounded())
        guard radius >= 1, offset != .zero else { return nil }
        let donor = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
        let donorRadius = Self.donorRadius(for: radius, mode: spot.mode)
        let donorBounds = Self.pixelBounds(around: donor, radius: donorRadius)
        let patchBounds = Self.pixelBounds(around: center, radius: radius).intersection(extent)
        guard extent.contains(donorBounds), !patchBounds.isEmpty else { return nil }
        self.center = center
        self.radius = radius
        self.offset = offset
        self.donor = donor
        self.donorRadius = donorRadius
        self.donorBounds = donorBounds
        self.patchBounds = patchBounds
    }

    static func supports(_ extent: CGRect) -> Bool {
        !extent.isEmpty && !extent.isInfinite && extent.minX.isFinite && extent.maxX.isFinite
            && extent.minY.isFinite && extent.maxY.isFinite
    }

    static func pixelPoint(_ fraction: CGPoint, in extent: CGRect) -> CGPoint {
        CGPoint(x: extent.minX + fraction.x * extent.width, y: extent.minY + fraction.y * extent.height)
    }

    static func ringRadius(for radius: CGFloat) -> CGFloat {
        radius + max(1, radius * 0.15)
    }

    static func donorRadius(for radius: CGFloat, mode: RetouchSpot.Mode) -> CGFloat {
        // A nearest-pixel ring tap can move by half a pixel along each axis.
        mode == .heal ? ringRadius(for: radius) + hypot(0.5, 0.5) : radius
    }

    /// Pixel cells whose centres are within the circle's bounding square.
    static func pixelBounds(around point: CGPoint, radius: CGFloat) -> CGRect {
        let x = ceil(point.x - radius - 0.5)
        let y = ceil(point.y - radius - 0.5)
        return CGRect(x: x, y: y, width: floor(point.x + radius - 0.5) + 1 - x,
                      height: floor(point.y + radius - 0.5) + 1 - y)
    }
}

enum RetouchKernels {
    private static let unitBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let valid = CIImage(color: .white).cropped(to: unitBounds)
    private static let toneBounds = CGRect(x: 0, y: 0, width: 2, height: 1)
    private static let zeroShift = CIImage(color: .black).cropped(to: toneBounds)

    static func donorOpacity(in source: CIImage, region: RetouchRegion) -> CIImage? {
        guard let mask = opaqueDonorMask?.apply(extent: region.donorBounds, arguments: [
            source.samplingNearest(), CIVector(cgPoint: region.donor), region.donorRadius,
        ]) else { return nil }
        return mask.applyingFilter("CIAreaMinimum", parameters: [
            kCIInputExtentKey: CIVector(cgRect: region.donorBounds),
        ])
    }

    static func patch(in source: CIImage, spot: RetouchSpot, region: RetouchRegion) -> CIImage? {
        let nearest = source.samplingNearest()
        guard let opacity = source.isOpaque ? valid : donorOpacity(in: source, region: region) else { return nil }
        var tone = zeroShift
        if spot.mode == .heal {
            let targetRing = RetouchRegion.pixelBounds(around: region.center, radius: region.donorRadius)
                .intersection(source.extent)
            guard let measured = ringShift?.apply(extent: toneBounds, roiCallback: { index, _ in
                index == 0 ? targetRing : region.donorBounds
            }, arguments: [
                nearest, nearest, CIVector(cgPoint: region.center), CIVector(cgPoint: region.offset),
                region.ringRadius, CIVector(x: source.extent.minX, y: source.extent.minY,
                                            z: source.extent.maxX, w: source.extent.maxY),
            ]) else { return nil }
            tone = measured
        }

        let opacityBounds = opacity.extent
        let extent = source.extent
        return fill?.apply(extent: region.patchBounds, roiCallback: { index, rect in
            switch index {
            case 0: return rect.intersection(extent)
            case 1: return rect.offsetBy(dx: region.offset.x, dy: region.offset.y).intersection(region.donorBounds)
            case 2: return toneBounds
            default: return opacityBounds
            }
        }, arguments: [
            source, nearest, tone, opacity, CIVector(cgPoint: region.center), CIVector(cgPoint: region.offset),
            CIVector(x: region.radius, y: spot.feather, z: spot.opacity),
            CIVector(x: 0.5, y: 0.5, z: opacityBounds.midX, w: opacityBounds.midY),
        ])
    }

    // A single transparent pixel in the donor footprint invalidates the spot.
    // Setting alpha to 1 keeps the mask's values independent of the source premultiplication.
    private static let opaqueDonorMask = CIColorKernel(source: """
        kernel vec4 opaqueRetouchDonor(__sample p, vec2 center, float radius) {
            float valid = (distance(destCoord(), center) > radius || p.a == 1.0) ? 1.0 : 0.0;
            return vec4(valid, valid, valid, 1.0);
        }
        """)

    // Shift the donor by the mean of paired ring differences (first pixel; the second is the target ring's own mean). At a clipped or translucent
    // target edge, only use pairs with usable target pixels.
    private static let ringShift = CIKernel(source: """
        kernel vec4 retouchRingShift(sampler target, sampler donor, vec2 center, vec2 offset,
                                    float radius, vec4 bounds) {
            vec3 delta = vec3(0.0);
            vec3 around = vec3(0.0);
            float count = 0.0;
            for (int i = 0; i < 16; i++) {
                float angle = float(i) * 0.3926990817;
                vec2 at = floor(center + radius * vec2(cos(angle), sin(angle))) + vec2(0.5);
                if (at.x >= bounds.x && at.y >= bounds.y && at.x < bounds.z && at.y < bounds.w) {
                    vec4 p = sample(target, samplerTransform(target, at));
                    if (p.a >= 0.01) {
                        vec4 q = sample(donor, samplerTransform(donor, at + offset));
                        delta += unpremultiply(p).rgb - unpremultiply(q).rgb;
                        around += unpremultiply(p).rgb;
                        count += 1.0;
                    }
                }
            }
            if (count < 3.0) { return vec4(0.0); }
            return vec4((destCoord().x < 1.0 ? delta : around) / count, 1.0);
        }
        """)

    /// Moves a colour from its source to the place being healed: the tone around that place plus the source's own detail.
    /// Where the two places differ in colour, the sum can be far more vivid than either, such as a deep blue where a dark
    /// detail beside a green leaf is copied onto grey. It keeps its brightness, and only as much colour as the surroundings
    /// or the source has. Wide-gamut colours, whose saturation is above 1, set their own limit in the same way.
    static let healedColor = """
        float healSaturation(vec3 c) {
            float high = max(c.r, max(c.g, c.b));
            return (high - min(c.r, min(c.g, c.b))) / (max(high, 0.0) + 0.01);
        }

        vec3 healedColor(vec3 around, vec3 source, vec3 sourceAround) {
            vec3 sum = around + (source - sourceAround);
            float limit = max(healSaturation(around), healSaturation(source)) + 0.1;
            float grey = max(dot(sum, vec3(0.2126, 0.7152, 0.0722)), 0.0);
            float high = max(sum.r, max(sum.g, sum.b));
            float excess = high - min(sum.r, min(sum.g, sum.b)) - limit * (high - grey);
            float allowed = limit * (grey + 0.01);
            return excess > allowed ? mix(vec3(grey), sum, allowed / excess) : sum;
        }

        """

    // Patch alpha is brush coverage for source-over stacking. The RGB channels are already
    // weighted by the destination alpha as well as coverage. Restore source alpha after stacking.
    private static let fill = CIKernel(source: healedColor + """
        kernel vec4 fillRetouchSpot(sampler target, sampler donor, sampler tone, sampler opacity,
                                    vec2 center, vec2 offset, vec3 brush, vec4 checks) {
            vec2 at = destCoord();
            float d = distance(at, center);
            if (d >= brush.x) { return vec4(0.0); }
            if (sample(opacity, samplerTransform(opacity, checks.zw)).r != 1.0) { return vec4(0.0); }
            vec4 shift = sample(tone, samplerTransform(tone, checks.xy));
            if (shift.a < 0.5) { return vec4(0.0); }
            float coverage = brush.z;
            if (brush.y > 0.0) {
                coverage *= 1.0 - smoothstep(brush.x * (1.0 - brush.y), brush.x, d);
            }
            vec4 p = sample(target, samplerTransform(target, at));
            vec4 q = sample(donor, samplerTransform(donor, at + offset));
            vec3 around = sample(tone, samplerTransform(tone, checks.xy + vec2(1.0, 0.0))).rgb;
            vec3 filled = shift.r == 0.0 && shift.g == 0.0 && shift.b == 0.0
                ? q.rgb : healedColor(around, q.rgb, around - shift.rgb);
            return vec4(filled * p.a * coverage, coverage);
        }
        """)

    static let restoreAlpha = CIColorKernel(source: """
        kernel vec4 restoreRetouchAlpha(__sample result, __sample source) {
            return vec4(result.rgb, source.a);
        }
        """)
}
