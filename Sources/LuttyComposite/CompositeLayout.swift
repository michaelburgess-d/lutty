import CoreGraphics
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Semantic role of a slot within a Composite layout template.
public enum CompositeSlotRole: String, Codable, CaseIterable, Hashable, Sendable {
    case background
    case focus
    case secondary
    case camera
    case card
}

/// Coordinate origin used when resolving normalized `CompositeRect` frames into pixel `CGRect`s.
///
/// Normalized `CompositeRect` coordinates always use **top-left origin** (`x: 0` at the left edge,
/// `y: 0` at the top edge, `0...1` fractions along each axis). Pass `.bottomLeft` to `resolvedFrames`
/// for Core Image / Metal / AppKit lower-left coordinate spaces (`PictureFit.flipped`).
public enum CompositeCoordinateOrigin: String, Codable, Hashable, Sendable {
    case topLeft
    case bottomLeft
}

/// Broad canvas aspect-ratio class used to select per-aspect slot geometry.
public enum CompositeAspectClass: String, Codable, CaseIterable, Hashable, Sendable, CodingKeyRepresentable {
    case landscape
    case portrait
    case square

    /// Classifies a canvas width and height into `.landscape` (`width / height > 1.15`),
    /// `.portrait` (`width / height < 0.87`), or `.square` otherwise.
    public static func classify(width: Double, height: Double) -> CompositeAspectClass {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            return .landscape
        }
        let ratio = width / height
        if ratio > 1.15 {
            return .landscape
        } else if ratio < 0.87 {
            return .portrait
        } else {
            return .square
        }
    }
}

/// Normalized rectangle expressed as fractions of the canvas (`0...1` along each axis)
/// in **top-left origin** coordinates (`x: 0` left, `y: 0` top).
public struct CompositeRect: Codable, Hashable, Sendable {
    public static let full = CompositeRect(x: 0, y: 0, width: 1, height: 1)

    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey {
        case x
        case y
        case width
        case height
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        guard x.isFinite else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "CompositeRect x must be finite."
            )
        }
        let y = try container.decode(Double.self, forKey: .y)
        guard y.isFinite else {
            throw DecodingError.dataCorruptedError(
                forKey: .y,
                in: container,
                debugDescription: "CompositeRect y must be finite."
            )
        }
        let width = try container.decode(Double.self, forKey: .width)
        guard width.isFinite, width >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .width,
                in: container,
                debugDescription: "CompositeRect width must be finite and non-negative."
            )
        }
        let height = try container.decode(Double.self, forKey: .height)
        guard height.isFinite, height >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .height,
                in: container,
                debugDescription: "CompositeRect height must be finite and non-negative."
            )
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Mask shape applied to a Composite slot or overlay part.
public enum CompositeSlotShape: Codable, Hashable, Sendable {
    case rectangle
    case rounded(cornerFraction: Double)
    case circle
    case squircle(cornerFraction: Double)
    case ellipse
    case pill

    public static let defaultSquircleCornerFraction: Double = 0.18

    private enum CodingKeys: String, CodingKey {
        case kind
        case cornerFraction
    }

    private enum Kind: String, Codable {
        case rectangle
        case rounded
        case circle
        case squircle
        case ellipse
        case pill
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .rectangle:
            self = .rectangle
        case .rounded:
            let fraction = try container.decode(Double.self, forKey: .cornerFraction)
            guard fraction.isFinite, fraction >= 0 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .cornerFraction,
                    in: container,
                    debugDescription: "CompositeSlotShape cornerFraction must be finite and non-negative."
                )
            }
            self = .rounded(cornerFraction: fraction)
        case .circle:
            self = .circle
        case .squircle:
            let fraction = try container.decodeIfPresent(Double.self, forKey: .cornerFraction)
                ?? Self.defaultSquircleCornerFraction
            guard fraction.isFinite, fraction >= 0 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .cornerFraction,
                    in: container,
                    debugDescription: "CompositeSlotShape squircle cornerFraction must be finite and non-negative."
                )
            }
            self = .squircle(cornerFraction: fraction)
        case .ellipse:
            self = .ellipse
        case .pill:
            self = .pill
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .rectangle:
            try container.encode(Kind.rectangle, forKey: .kind)
        case let .rounded(cornerFraction):
            try container.encode(Kind.rounded, forKey: .kind)
            try container.encode(cornerFraction, forKey: .cornerFraction)
        case .circle:
            try container.encode(Kind.circle, forKey: .kind)
        case let .squircle(cornerFraction):
            try container.encode(Kind.squircle, forKey: .kind)
            try container.encode(cornerFraction, forKey: .cornerFraction)
        case .ellipse:
            try container.encode(Kind.ellipse, forKey: .kind)
        case .pill:
            try container.encode(Kind.pill, forKey: .kind)
        }
    }
}

/// Content scaling mode inside a Composite slot.
public enum CompositeSlotFit: String, Codable, CaseIterable, Hashable, Sendable {
    case fill
    case fit
}

/// Optional border styling for a Composite slot.
public struct CompositeSlotBorder: Codable, Hashable, Sendable {
    public var widthFraction: Double
    public var colorHex: String

    public init(widthFraction: Double, colorHex: String) {
        self.widthFraction = widthFraction
        self.colorHex = colorHex
    }

    private enum CodingKeys: String, CodingKey {
        case widthFraction
        case colorHex
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let widthFraction = try container.decode(Double.self, forKey: .widthFraction)
        guard widthFraction.isFinite, widthFraction >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .widthFraction,
                in: container,
                debugDescription: "CompositeSlotBorder widthFraction must be finite and non-negative."
            )
        }
        let colorHex = try container.decode(String.self, forKey: .colorHex)
        guard !colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .colorHex,
                in: container,
                debugDescription: "CompositeSlotBorder colorHex must not be empty."
            )
        }
        self.widthFraction = widthFraction
        self.colorHex = colorHex
    }
}

/// Optional drop-shadow parameters for a Composite slot.
public struct CompositeSlotShadow: Codable, Hashable, Sendable {
    public var opacity: Double
    public var blurFraction: Double
    public var offsetYFraction: Double

    public init(opacity: Double, blurFraction: Double, offsetYFraction: Double) {
        self.opacity = opacity
        self.blurFraction = blurFraction
        self.offsetYFraction = offsetYFraction
    }

    private enum CodingKeys: String, CodingKey {
        case opacity
        case blurFraction
        case offsetYFraction
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let opacity = try container.decode(Double.self, forKey: .opacity)
        guard opacity.isFinite, (0.0...1.0).contains(opacity) else {
            throw DecodingError.dataCorruptedError(
                forKey: .opacity,
                in: container,
                debugDescription: "CompositeSlotShadow opacity must be finite and within 0...1."
            )
        }
        let blurFraction = try container.decode(Double.self, forKey: .blurFraction)
        guard blurFraction.isFinite, blurFraction >= 0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .blurFraction,
                in: container,
                debugDescription: "CompositeSlotShadow blurFraction must be finite and non-negative."
            )
        }
        let offsetYFraction = try container.decode(Double.self, forKey: .offsetYFraction)
        guard offsetYFraction.isFinite else {
            throw DecodingError.dataCorruptedError(
                forKey: .offsetYFraction,
                in: container,
                debugDescription: "CompositeSlotShadow offsetYFraction must be finite."
            )
        }
        self.opacity = opacity
        self.blurFraction = blurFraction
        self.offsetYFraction = offsetYFraction
    }
}

/// Optional normalized focal anchor inside a Composite slot (`0...1` along each axis, top-left origin).
public struct CompositeSlotAnchor: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey {
        case x
        case y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        guard x.isFinite, (0.0...1.0).contains(x) else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "CompositeSlotAnchor x must be finite and within 0...1."
            )
        }
        let y = try container.decode(Double.self, forKey: .y)
        guard y.isFinite, (0.0...1.0).contains(y) else {
            throw DecodingError.dataCorruptedError(
                forKey: .y,
                in: container,
                debugDescription: "CompositeSlotAnchor y must be finite and within 0...1."
            )
        }
        self.x = x
        self.y = y
    }
}

/// Single placement slot in a Composite layout template.
public struct CompositeSlot: Codable, Hashable, Sendable {
    /// Stable slot identifier, unique within a layout's slot list (defaults to `role.rawValue`).
    public var id: String
    public var role: CompositeSlotRole
    public var frame: CompositeRect
    public var shape: CompositeSlotShape
    public var fit: CompositeSlotFit
    public var hasShadow: Bool
    public var zOrder: Int
    public var border: CompositeSlotBorder?
    public var shadow: CompositeSlotShadow?
    public var isMirrored: Bool
    public var anchor: CompositeSlotAnchor?
    /// Optional alpha-cutout visual border graphic composited above the clipped slot content.
    public var visualBorder: VisualBorderSpec?
    /// Optional identifier of the applied `RecordPartStyle` preset.
    public var styleID: String?
    /// Optional slot opacity (`0...1`; defaults to `1.0` when `nil`).
    public var opacity: Double?
    /// Optional surface backdrop style rendered behind content inside the clipped shape.
    public var backdropStyle: CompositeBackdropStyle?
    /// When `true`, interactive canvas drags/resizes ignore this slot until unlocked.
    public var isLocked: Bool
    /// When `true`, this slot is skipped during composition.
    public var isHidden: Bool

    /// Effective opacity clamped into `0...1`, defaulting to `1.0` when `opacity == nil`.
    public var effectiveOpacity: Double {
        guard let opacity, opacity.isFinite else { return 1.0 }
        return min(1.0, max(0.0, opacity))
    }

    public init(
        id: String? = nil,
        role: CompositeSlotRole,
        frame: CompositeRect,
        shape: CompositeSlotShape = .rectangle,
        fit: CompositeSlotFit = .fill,
        hasShadow: Bool = false,
        zOrder: Int = 0,
        border: CompositeSlotBorder? = nil,
        shadow: CompositeSlotShadow? = nil,
        isMirrored: Bool = false,
        anchor: CompositeSlotAnchor? = nil,
        visualBorder: VisualBorderSpec? = nil,
        styleID: String? = nil,
        opacity: Double? = nil,
        backdropStyle: CompositeBackdropStyle? = nil,
        isLocked: Bool = false,
        isHidden: Bool = false
    ) {
        self.id = id ?? role.rawValue
        self.role = role
        self.frame = frame
        self.shape = shape
        self.fit = fit
        self.hasShadow = hasShadow
        self.zOrder = zOrder
        self.border = border
        self.shadow = shadow
        self.isMirrored = isMirrored
        self.anchor = anchor
        self.visualBorder = visualBorder
        self.styleID = styleID
        self.opacity = opacity
        self.backdropStyle = backdropStyle
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case frame
        case shape
        case fit
        case hasShadow
        case zOrder
        case zIndex
        case border
        case shadow
        case isMirrored
        case anchor
        case visualBorder
        case styleID
        case opacity
        case backdropStyle
        case isLocked
        case locked
        case isHidden
        case hidden
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let role = try container.decode(CompositeSlotRole.self, forKey: .role)
        if let decodedID = try container.decodeIfPresent(String.self, forKey: .id) {
            guard !decodedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .id,
                    in: container,
                    debugDescription: "CompositeSlot id must not be empty."
                )
            }
            self.id = decodedID
        } else {
            self.id = role.rawValue
        }
        self.role = role
        self.frame = try container.decode(CompositeRect.self, forKey: .frame)
        self.shape = try container.decodeIfPresent(CompositeSlotShape.self, forKey: .shape) ?? .rectangle
        self.fit = try container.decodeIfPresent(CompositeSlotFit.self, forKey: .fit) ?? .fill
        self.hasShadow = try container.decodeIfPresent(Bool.self, forKey: .hasShadow) ?? false
        self.zOrder = try container.decodeIfPresent(Int.self, forKey: .zOrder)
            ?? container.decodeIfPresent(Int.self, forKey: .zIndex)
            ?? 0
        self.border = try container.decodeIfPresent(CompositeSlotBorder.self, forKey: .border)
        self.shadow = try container.decodeIfPresent(CompositeSlotShadow.self, forKey: .shadow)
        self.isMirrored = try container.decodeIfPresent(Bool.self, forKey: .isMirrored) ?? false
        self.anchor = try container.decodeIfPresent(CompositeSlotAnchor.self, forKey: .anchor)
        self.visualBorder = try container.decodeIfPresent(VisualBorderSpec.self, forKey: .visualBorder)
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        if let decodedOpacity = try container.decodeIfPresent(Double.self, forKey: .opacity) {
            guard decodedOpacity.isFinite, (0.0...1.0).contains(decodedOpacity) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .opacity,
                    in: container,
                    debugDescription: "CompositeSlot opacity must be finite and within 0...1."
                )
            }
            self.opacity = decodedOpacity
        } else {
            self.opacity = nil
        }
        self.backdropStyle = try container.decodeIfPresent(CompositeBackdropStyle.self, forKey: .backdropStyle)
        self.isLocked = try container.decodeIfPresent(Bool.self, forKey: .isLocked)
            ?? container.decodeIfPresent(Bool.self, forKey: .locked)
            ?? false
        self.isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden)
            ?? container.decodeIfPresent(Bool.self, forKey: .hidden)
            ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(frame, forKey: .frame)
        try container.encode(shape, forKey: .shape)
        try container.encode(fit, forKey: .fit)
        try container.encode(hasShadow, forKey: .hasShadow)
        try container.encode(zOrder, forKey: .zOrder)
        try container.encodeIfPresent(border, forKey: .border)
        try container.encodeIfPresent(shadow, forKey: .shadow)
        try container.encode(isMirrored, forKey: .isMirrored)
        try container.encodeIfPresent(anchor, forKey: .anchor)
        try container.encodeIfPresent(visualBorder, forKey: .visualBorder)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        try container.encodeIfPresent(opacity, forKey: .opacity)
        try container.encodeIfPresent(backdropStyle, forKey: .backdropStyle)
        if isLocked {
            try container.encode(true, forKey: .isLocked)
        }
        if isHidden {
            try container.encode(true, forKey: .isHidden)
        }
    }
}

/// Validation errors thrown by `CompositeLayout.validate()`.
public enum CompositeLayoutValidationError: LocalizedError, Equatable, Sendable {
    case emptyLayoutID
    case emptySlotID(scope: String)
    case duplicateSlotID(id: String, scope: String)
    case invalidRect(slotID: String, scope: String, detail: String)
    case invalidShape(slotID: String, scope: String, detail: String)
    case invalidBorder(slotID: String, scope: String, detail: String)
    case invalidShadow(slotID: String, scope: String, detail: String)
    case invalidAnchor(slotID: String, scope: String, detail: String)
    case invalidOpacity(slotID: String, scope: String, detail: String)
    case invalidVisualBorder(slotID: String, scope: String, detail: String)
    case invalidOverlayPart(partID: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .emptyLayoutID:
            return "CompositeLayout id must not be empty."
        case let .emptySlotID(scope):
            return "CompositeSlot id must not be empty in \(scope)."
        case let .duplicateSlotID(id, scope):
            return "Duplicate CompositeSlot id '\(id)' in \(scope)."
        case let .invalidRect(slotID, scope, detail):
            return "Invalid frame for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidShape(slotID, scope, detail):
            return "Invalid shape for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidBorder(slotID, scope, detail):
            return "Invalid border for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidShadow(slotID, scope, detail):
            return "Invalid shadow for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidAnchor(slotID, scope, detail):
            return "Invalid anchor for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidOpacity(slotID, scope, detail):
            return "Invalid opacity for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidVisualBorder(slotID, scope, detail):
            return "Invalid visualBorder for slot '\(slotID)' in \(scope): \(detail)"
        case let .invalidOverlayPart(partID, detail):
            return "Invalid custom overlay part '\(partID)': \(detail)"
        }
    }
}

/// Layout template describing where sources sit on the Composite canvas.
public struct CompositeLayout: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var number: Int
    public var slots: [CompositeSlot]
    /// Optional per-aspect-ratio slot overrides (e.g. `.portrait` for 9:16 vertical canvases).
    public var aspectVariants: [CompositeAspectClass: [CompositeSlot]]?
    /// Optional user-added standalone image and text overlay parts composited in unified Z-order with `slots`.
    public var customParts: [CompositeOverlayPart]?

    public init(
        id: String,
        name: String,
        number: Int,
        slots: [CompositeSlot],
        aspectVariants: [CompositeAspectClass: [CompositeSlot]]? = nil,
        customParts: [CompositeOverlayPart]? = nil
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.slots = slots
        self.aspectVariants = aspectVariants
        self.customParts = customParts
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case number
        case slots
        case aspectVariants
        case customParts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.number = try container.decode(Int.self, forKey: .number)
        self.slots = try container.decode([CompositeSlot].self, forKey: .slots)
        self.aspectVariants = try container.decodeIfPresent(
            [CompositeAspectClass: [CompositeSlot]].self,
            forKey: .aspectVariants
        )
        self.customParts = try container.decodeIfPresent(
            [CompositeOverlayPart].self,
            forKey: .customParts
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(number, forKey: .number)
        try container.encode(slots, forKey: .slots)
        try container.encodeIfPresent(aspectVariants, forKey: .aspectVariants)
        try container.encodeIfPresent(customParts, forKey: .customParts)
    }

    /// Validates layout metadata, slot & overlay-part identifiers (non-empty and unique),
    /// finite non-negative rects, shapes, and optional compositor properties.
    public func validate() throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CompositeLayoutValidationError.emptyLayoutID
        }
        var partIDs: Set<String> = []
        if let customParts {
            for part in customParts {
                try part.validate(scope: "customParts")
                guard partIDs.insert(part.id).inserted else {
                    throw CompositeLayoutValidationError.duplicateSlotID(id: part.id, scope: "customParts")
                }
            }
        }
        try Self.validateSlotList(slots, scope: "default slots", reservedIDs: partIDs)
        if let aspectVariants {
            for aspect in CompositeAspectClass.allCases {
                if let variantSlots = aspectVariants[aspect] {
                    try Self.validateSlotList(
                        variantSlots,
                        scope: "aspect variant '\(aspect.rawValue)'",
                        reservedIDs: partIDs
                    )
                }
            }
        }
    }

    private static func validateSlotList(
        _ slotList: [CompositeSlot],
        scope: String,
        reservedIDs: Set<String> = []
    ) throws {
        var seenIDs: Set<String> = reservedIDs
        for slot in slotList {
            let trimmedID = slot.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty else {
                throw CompositeLayoutValidationError.emptySlotID(scope: scope)
            }
            guard seenIDs.insert(slot.id).inserted else {
                throw CompositeLayoutValidationError.duplicateSlotID(id: slot.id, scope: scope)
            }
            let frame = slot.frame
            guard frame.x.isFinite, frame.y.isFinite, frame.width.isFinite, frame.height.isFinite else {
                throw CompositeLayoutValidationError.invalidRect(
                    slotID: slot.id,
                    scope: scope,
                    detail: "All coordinates must be finite."
                )
            }
            guard frame.width >= 0, frame.height >= 0 else {
                throw CompositeLayoutValidationError.invalidRect(
                    slotID: slot.id,
                    scope: scope,
                    detail: "Width and height must be non-negative."
                )
            }
            switch slot.shape {
            case let .rounded(cornerFraction), let .squircle(cornerFraction):
                guard cornerFraction.isFinite, cornerFraction >= 0 else {
                    throw CompositeLayoutValidationError.invalidShape(
                        slotID: slot.id,
                        scope: scope,
                        detail: "cornerFraction must be finite and non-negative."
                    )
                }
            case .rectangle, .circle, .ellipse, .pill:
                break
            }
            if let opacity = slot.opacity {
                guard opacity.isFinite, (0.0...1.0).contains(opacity) else {
                    throw CompositeLayoutValidationError.invalidOpacity(
                        slotID: slot.id,
                        scope: scope,
                        detail: "opacity must be finite and within 0...1."
                    )
                }
            }
            if let border = slot.border {
                guard border.widthFraction.isFinite, border.widthFraction >= 0 else {
                    throw CompositeLayoutValidationError.invalidBorder(
                        slotID: slot.id,
                        scope: scope,
                        detail: "widthFraction must be finite and non-negative."
                    )
                }
                guard !border.colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CompositeLayoutValidationError.invalidBorder(
                        slotID: slot.id,
                        scope: scope,
                        detail: "colorHex must not be empty."
                    )
                }
            }
            if let shadow = slot.shadow {
                guard shadow.opacity.isFinite, (0.0...1.0).contains(shadow.opacity) else {
                    throw CompositeLayoutValidationError.invalidShadow(
                        slotID: slot.id,
                        scope: scope,
                        detail: "opacity must be finite and within 0...1."
                    )
                }
                guard shadow.blurFraction.isFinite, shadow.blurFraction >= 0 else {
                    throw CompositeLayoutValidationError.invalidShadow(
                        slotID: slot.id,
                        scope: scope,
                        detail: "blurFraction must be finite and non-negative."
                    )
                }
                guard shadow.offsetYFraction.isFinite else {
                    throw CompositeLayoutValidationError.invalidShadow(
                        slotID: slot.id,
                        scope: scope,
                        detail: "offsetYFraction must be finite."
                    )
                }
            }
            if let anchor = slot.anchor {
                guard anchor.x.isFinite, (0.0...1.0).contains(anchor.x),
                      anchor.y.isFinite, (0.0...1.0).contains(anchor.y) else {
                    throw CompositeLayoutValidationError.invalidAnchor(
                        slotID: slot.id,
                        scope: scope,
                        detail: "Anchor x and y must be finite and within 0...1."
                    )
                }
            }
            if let visualBorder = slot.visualBorder, let problem = visualBorder.validationProblem() {
                throw CompositeLayoutValidationError.invalidVisualBorder(
                    slotID: slot.id,
                    scope: scope,
                    detail: problem
                )
            }
        }
    }

    /// Resolves one normalized `CompositeRect` + `CompositeSlotShape` into canvas pixel coordinates.
    public static func resolveRect(
        _ frame: CompositeRect,
        shape: CompositeSlotShape,
        canvasWidth: Double,
        canvasHeight: Double,
        origin: CompositeCoordinateOrigin = .topLeft,
        snapToPixels: Bool = false
    ) -> CGRect {
        guard canvasWidth.isFinite, canvasHeight.isFinite, canvasWidth > 0, canvasHeight > 0 else {
            return .zero
        }
        let maxCanvasX = floor(canvasWidth)
        let maxCanvasY = floor(canvasHeight)
        let rawX = frame.x * canvasWidth
        let rawY = frame.y * canvasHeight
        let rawWidth = max(0, frame.width * canvasWidth)
        let rawHeight = max(0, frame.height * canvasHeight)

        let topLeftRect: CGRect
        switch shape {
        case .circle:
            let centerX = rawX + rawWidth * 0.5
            let centerY = rawY + rawHeight * 0.5
            if snapToPixels {
                let maxDiameter = max(0.0, min(maxCanvasX, maxCanvasY))
                let diameter = min(max(0.0, min(rawWidth, rawHeight).rounded()), maxDiameter)
                let x = min(max(0.0, (centerX - diameter * 0.5).rounded()), max(0.0, maxCanvasX - diameter))
                let y = min(max(0.0, (centerY - diameter * 0.5).rounded()), max(0.0, maxCanvasY - diameter))
                topLeftRect = CGRect(x: x, y: y, width: diameter, height: diameter)
            } else {
                let diameter = min(rawWidth, rawHeight)
                topLeftRect = CGRect(
                    x: centerX - diameter * 0.5,
                    y: centerY - diameter * 0.5,
                    width: diameter,
                    height: diameter
                )
            }
        case .rectangle, .rounded, .squircle, .ellipse, .pill:
            if snapToPixels {
                let minX = min(max(0.0, rawX.rounded()), maxCanvasX)
                let maxX = min(max(minX, (rawX + rawWidth).rounded()), maxCanvasX)
                let minY = min(max(0.0, rawY.rounded()), maxCanvasY)
                let maxY = min(max(minY, (rawY + rawHeight).rounded()), maxCanvasY)
                topLeftRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            } else {
                topLeftRect = CGRect(x: rawX, y: rawY, width: rawWidth, height: rawHeight)
            }
        }

        switch origin {
        case .topLeft:
            return topLeftRect
        case .bottomLeft:
            return PictureFit.flipped(topLeftRect, height: CGFloat(canvasHeight))
        }
    }

    /// Returns the slot list for the given canvas dimensions, selecting a matching
    /// `aspectVariants` entry when present or falling back to `slots`.
    public func slots(for canvasWidth: Double, canvasHeight: Double) -> [CompositeSlot] {
        guard canvasWidth.isFinite, canvasHeight.isFinite, canvasWidth > 0, canvasHeight > 0 else {
            return slots
        }
        let aspectClass = CompositeAspectClass.classify(width: canvasWidth, height: canvasHeight)
        if let variant = aspectVariants?[aspectClass], !variant.isEmpty {
            return variant
        }
        return slots
    }

    /// Resolves each active slot's normalized top-left frame into canvas pixel coordinates, sorted
    /// deterministically by `zOrder` with original slot index as tiebreaker when two slots share the same `zOrder`.
    ///
    /// - Parameters:
    ///   - canvasWidth: Canvas width in pixels.
    ///   - canvasHeight: Canvas height in pixels.
    ///   - origin: Coordinate origin for returned rectangles (`.topLeft` for SwiftUI/top-down UI,
    ///     `.bottomLeft` via `PictureFit.flipped` for Core Image/Metal). Defaults to `.topLeft`.
    ///   - snapToPixels: When `true`, snaps slot bounds to integral pixel boundaries clamped within
    ///     `(0, 0, canvasWidth, canvasHeight)` (keeping circles centered with an integral diameter)
    ///     to avoid subpixel compositing seams. Defaults to `false`.
    ///
    /// Circular slots always resolve to a square `CGRect` centered within the slot's fractional box
    /// so circles remain circular at any canvas aspect ratio (16:9, 9:16, 1:1).
    public func resolvedFrames(
        canvasWidth: Double,
        canvasHeight: Double,
        origin: CompositeCoordinateOrigin = .topLeft,
        snapToPixels: Bool = false
    ) -> [(CompositeSlot, CGRect)] {
        let activeSlots = slots(for: canvasWidth, canvasHeight: canvasHeight)
        let orderedSlots = activeSlots.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.zOrder != rhs.element.zOrder {
                    return lhs.element.zOrder < rhs.element.zOrder
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        guard canvasWidth.isFinite, canvasHeight.isFinite, canvasWidth > 0, canvasHeight > 0 else {
            return orderedSlots.map { ($0, .zero) }
        }

        return orderedSlots.map { slot in
            let rect = Self.resolveRect(
                slot.frame,
                shape: slot.shape,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                origin: origin,
                snapToPixels: snapToPixels
            )
            return (slot, rect)
        }
    }

    /// Resolves each custom overlay part's normalized top-left frame into canvas pixel coordinates,
    /// sorted deterministically by `zOrder` with array index tiebreak.
    public func resolvedOverlayFrames(
        canvasWidth: Double,
        canvasHeight: Double,
        origin: CompositeCoordinateOrigin = .topLeft,
        snapToPixels: Bool = false
    ) -> [(CompositeOverlayPart, CGRect)] {
        let parts = customParts ?? []
        let ordered = parts.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.zOrder != rhs.element.zOrder {
                    return lhs.element.zOrder < rhs.element.zOrder
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        guard canvasWidth.isFinite, canvasHeight.isFinite, canvasWidth > 0, canvasHeight > 0 else {
            return ordered.map { ($0, .zero) }
        }

        return ordered.map { part in
            let rect = Self.resolveRect(
                part.frame,
                shape: part.shape,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                origin: origin,
                snapToPixels: snapToPixels
            )
            return (part, rect)
        }
    }

    // MARK: - Studio Lookup, Layer Order & Part Mutations

    /// Returns the ordered IDs of all slots and custom overlay parts in exact draw order (back-to-front).
    public func unifiedLayerOrder(aspectClass: CompositeAspectClass? = nil) -> [String] {
        unifiedLayerEntries(aspectClass: aspectClass).map(\.id)
    }

    /// Finds a slot by identifier in `slots` (or `aspectVariants[aspectClass]` when specified and present).
    public func slot(id: String, aspectClass: CompositeAspectClass? = nil) -> CompositeSlot? {
        if let aspectClass, let variant = aspectVariants?[aspectClass], !variant.isEmpty {
            return variant.first { $0.id == id }
        }
        return slots.first { $0.id == id }
    }

    /// Finds a custom overlay part by identifier.
    public func customPart(id: String) -> CompositeOverlayPart? {
        customParts?.first { $0.id == id }
    }

    /// Returns a copy with slot `id` mutated in place (no-op if not found).
    public func updatingSlot(
        id: String,
        aspectClass: CompositeAspectClass? = nil,
        _ transform: (inout CompositeSlot) -> Void
    ) -> CompositeLayout {
        var copy = self
        if let aspectClass, var variant = copy.aspectVariants?[aspectClass],
           let idx = variant.firstIndex(where: { $0.id == id }) {
            transform(&variant[idx])
            copy.aspectVariants?[aspectClass] = variant
            return copy
        }
        if let idx = copy.slots.firstIndex(where: { $0.id == id }) {
            transform(&copy.slots[idx])
        }
        return copy
    }

    /// Returns a copy with custom overlay part `id` mutated in place (no-op if not found).
    public func updatingCustomPart(
        id: String,
        _ transform: (inout CompositeOverlayPart) -> Void
    ) -> CompositeLayout {
        var copy = self
        guard var parts = copy.customParts, let idx = parts.firstIndex(where: { $0.id == id }) else {
            return copy
        }
        transform(&parts[idx])
        copy.customParts = parts
        return copy
    }

    /// Returns a copy with `part` appended (or replaced if an overlay part with the same `id` exists).
    public func addingCustomPart(_ part: CompositeOverlayPart) -> CompositeLayout {
        var copy = self
        var parts = copy.customParts ?? []
        if let idx = parts.firstIndex(where: { $0.id == part.id }) {
            parts[idx] = part
        } else {
            parts.append(part)
        }
        copy.customParts = parts
        return copy
    }

    /// Returns a copy with custom overlay part `id` removed (clearing `customParts` to `nil` when empty).
    public func removingCustomPart(id: String) -> CompositeLayout {
        var copy = self
        guard var parts = copy.customParts else { return copy }
        parts.removeAll { $0.id == id }
        copy.customParts = parts.isEmpty ? nil : parts
        return copy
    }

    /// Duplicates custom overlay part `id` with a fresh unique identifier and nudged frame.
    public func duplicatingCustomPart(
        id: String,
        newID: String? = nil,
        offset: Double = 0.03
    ) -> CompositeLayout {
        guard let source = customPart(id: id) else { return self }
        var usedIDs = Set(slots.map(\.id))
        if let aspectVariants {
            for variant in aspectVariants.values {
                usedIDs.formUnion(variant.map(\.id))
            }
        }
        if let customParts {
            usedIDs.formUnion(customParts.map(\.id))
        }
        let resolvedID: String
        if let candidate = newID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !candidate.isEmpty,
           !usedIDs.contains(candidate) {
            resolvedID = candidate
        } else {
            var counter = 2
            var candidate = "\(source.id)-\(counter)"
            while usedIDs.contains(candidate) {
                counter += 1
                candidate = "\(source.id)-\(counter)"
            }
            resolvedID = candidate
        }
        let maxZ = unifiedLayerEntries(aspectClass: nil).map(\.zOrder).max() ?? source.zOrder
        var duplicate = source
        duplicate.id = resolvedID
        duplicate.name = "\(source.name) Copy"
        duplicate.zOrder = maxZ + 1
        duplicate.isLocked = false
        duplicate.frame = CompositeLayoutGeometry.clamped(
            CompositeRect(
                x: source.frame.x + offset,
                y: source.frame.y + offset,
                width: source.frame.width,
                height: source.frame.height
            )
        )
        return addingCustomPart(duplicate)
    }

    /// Applies `style` to the slot or custom overlay part matching `targetID`.
    public func applyingStyle(
        _ style: RecordPartStyle,
        to targetID: String,
        aspectClass: CompositeAspectClass? = nil
    ) -> CompositeLayout {
        if slot(id: targetID, aspectClass: aspectClass) != nil {
            return updatingSlot(id: targetID, aspectClass: aspectClass) { slot in
                slot = style.applying(to: slot)
            }
        }
        if customPart(id: targetID) != nil {
            return updatingCustomPart(id: targetID) { part in
                part = style.applying(to: part)
            }
        }
        return self
    }

    /// Moves the slot or custom overlay part `id` strictly in front of all other layers.
    public mutating func bringToFront(id: String, aspectClass: CompositeAspectClass? = nil) {
        self = bringingToFront(id: id, aspectClass: aspectClass)
    }

    /// Returns a copy with slot or custom overlay part `id` moved strictly to the front of all layers.
    public func bringingToFront(id: String, aspectClass: CompositeAspectClass? = nil) -> CompositeLayout {
        reorderLayer(id: id, aspectClass: aspectClass) { entries, pos in
            guard pos < entries.count - 1 else { return }
            let item = entries.remove(at: pos)
            entries.append(item)
        }
    }

    /// Moves the slot or custom overlay part `id` forward by one step in unified Z-order.
    public mutating func bringForward(id: String, aspectClass: CompositeAspectClass? = nil) {
        self = bringingForward(id: id, aspectClass: aspectClass)
    }

    /// Returns a copy with slot or custom overlay part `id` moved forward by one step in unified Z-order.
    public func bringingForward(id: String, aspectClass: CompositeAspectClass? = nil) -> CompositeLayout {
        reorderLayer(id: id, aspectClass: aspectClass) { entries, pos in
            guard pos < entries.count - 1 else { return }
            entries.swapAt(pos, pos + 1)
        }
    }

    /// Moves the slot or custom overlay part `id` backward by one step in unified Z-order.
    public mutating func sendBackward(id: String, aspectClass: CompositeAspectClass? = nil) {
        self = sendingBackward(id: id, aspectClass: aspectClass)
    }

    /// Returns a copy with slot or custom overlay part `id` moved backward by one step in unified Z-order.
    public func sendingBackward(id: String, aspectClass: CompositeAspectClass? = nil) -> CompositeLayout {
        reorderLayer(id: id, aspectClass: aspectClass) { entries, pos in
            guard pos > 0 else { return }
            entries.swapAt(pos, pos - 1)
        }
    }

    /// Moves the slot or custom overlay part `id` strictly behind all other layers.
    public mutating func sendToBack(id: String, aspectClass: CompositeAspectClass? = nil) {
        self = sendingToBack(id: id, aspectClass: aspectClass)
    }

    /// Returns a copy with slot or custom overlay part `id` moved strictly to the back of all layers.
    public func sendingToBack(id: String, aspectClass: CompositeAspectClass? = nil) -> CompositeLayout {
        reorderLayer(id: id, aspectClass: aspectClass) { entries, pos in
            guard pos > 0 else { return }
            let item = entries.remove(at: pos)
            entries.insert(item, at: 0)
        }
    }

    private struct UnifiedLayerEntry {
        let id: String
        let isCustomPart: Bool
        let arrayIndex: Int
        let zOrder: Int
    }

    private func unifiedLayerEntries(aspectClass: CompositeAspectClass?) -> [UnifiedLayerEntry] {
        let activeSlots: [CompositeSlot]
        if let aspectClass, let variant = aspectVariants?[aspectClass], !variant.isEmpty {
            activeSlots = variant
        } else {
            activeSlots = slots
        }
        var entries: [UnifiedLayerEntry] = []
        entries.reserveCapacity(activeSlots.count + (customParts?.count ?? 0))
        for (idx, slot) in activeSlots.enumerated() {
            entries.append(UnifiedLayerEntry(id: slot.id, isCustomPart: false, arrayIndex: idx, zOrder: slot.zOrder))
        }
        if let customParts {
            for (idx, part) in customParts.enumerated() {
                entries.append(UnifiedLayerEntry(id: part.id, isCustomPart: true, arrayIndex: idx, zOrder: part.zOrder))
            }
        }
        entries.sort { lhs, rhs in
            if lhs.zOrder != rhs.zOrder {
                return lhs.zOrder < rhs.zOrder
            }
            let lhsRank = lhs.isCustomPart ? 1 : 0
            let rhsRank = rhs.isCustomPart ? 1 : 0
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.arrayIndex < rhs.arrayIndex
        }
        return entries
    }

    private func reorderLayer(
        id: String,
        aspectClass: CompositeAspectClass?,
        mutate: (inout [UnifiedLayerEntry], Int) -> Void
    ) -> CompositeLayout {
        var entries = unifiedLayerEntries(aspectClass: aspectClass)
        guard let pos = entries.firstIndex(where: { $0.id == id }) else {
            return self
        }
        mutate(&entries, pos)

        var copy = self
        let usesVariant = aspectClass.flatMap { copy.aspectVariants?[$0] }.map { !$0.isEmpty } ?? false
        var updatedVariant = usesVariant ? (copy.aspectVariants?[aspectClass!] ?? []) : []
        var updatedParts = copy.customParts ?? []

        for (newZ, entry) in entries.enumerated() {
            if entry.isCustomPart {
                updatedParts[entry.arrayIndex].zOrder = newZ
            } else if usesVariant {
                updatedVariant[entry.arrayIndex].zOrder = newZ
            } else {
                copy.slots[entry.arrayIndex].zOrder = newZ
            }
        }

        if usesVariant, let aspectClass {
            copy.aspectVariants?[aspectClass] = updatedVariant
        }
        if copy.customParts != nil {
            copy.customParts = updatedParts
        }
        return copy
    }

    /// Look up one of the nine built-in Composite layouts by identifier.
    public static func builtIn(id: String) -> CompositeLayout? {
        builtIn.first { $0.id == id }
    }

    /// The nine built-in Composite layouts (keys 1–9).
    public static let builtIn: [CompositeLayout] = [
        // 1. Presenter: Background fills the frame. Focus sits in a large central panel with rounded corners and shadow. Camera is a circle at top left (centered top on portrait).
        CompositeLayout(
            id: "presenter",
            name: "Presenter",
            number: 1,
            slots: [
                CompositeSlot(
                    id: "background",
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: CompositeRect(x: 0.14, y: 0.08, width: 0.80, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: CompositeRect(x: 0.03, y: 0.04, width: 0.20, height: 0.35),
                    shape: .circle,
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 2
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "background",
                        role: .background,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fill,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: CompositeRect(x: 0.05, y: 0.29, width: 0.90, height: 0.65),
                        shape: .rounded(cornerFraction: 0.025),
                        fit: .fit,
                        hasShadow: true,
                        zOrder: 1
                    ),
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: CompositeRect(x: 0.30, y: 0.04, width: 0.40, height: 0.225),
                        shape: .circle,
                        fit: .fill,
                        hasShadow: true,
                        zOrder: 2
                    ),
                ],
            ]
        ),

        // 2. Presenter with thumbnail: As Presenter, plus Secondary as a small rounded square in a corner.
        CompositeLayout(
            id: "presenter-thumbnail",
            name: "Presenter with Thumbnail",
            number: 2,
            slots: [
                CompositeSlot(
                    id: "background",
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: CompositeRect(x: 0.14, y: 0.08, width: 0.80, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    id: "secondary",
                    role: .secondary,
                    frame: CompositeRect(x: 0.03, y: 0.66, width: 0.18, height: 0.26),
                    shape: .rounded(cornerFraction: 0.04),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 2
                ),
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: CompositeRect(x: 0.03, y: 0.04, width: 0.20, height: 0.35),
                    shape: .circle,
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 3
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "background",
                        role: .background,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fill,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: CompositeRect(x: 0.05, y: 0.26, width: 0.90, height: 0.68),
                        shape: .rounded(cornerFraction: 0.025),
                        fit: .fit,
                        hasShadow: true,
                        zOrder: 1
                    ),
                    CompositeSlot(
                        id: "secondary",
                        role: .secondary,
                        frame: CompositeRect(x: 0.56, y: 0.05, width: 0.39, height: 0.17),
                        shape: .rounded(cornerFraction: 0.04),
                        fit: .fill,
                        hasShadow: true,
                        zOrder: 2
                    ),
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: CompositeRect(x: 0.05, y: 0.04, width: 0.34, height: 0.19),
                        shape: .circle,
                        fit: .fill,
                        hasShadow: true,
                        zOrder: 3
                    ),
                ],
            ]
        ),

        // 3. Side by side: Camera on one third, Focus on two thirds, over Background (stacked vertically on portrait).
        CompositeLayout(
            id: "side-by-side",
            name: "Side by Side",
            number: 3,
            slots: [
                CompositeSlot(
                    id: "background",
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: CompositeRect(x: 0.03, y: 0.08, width: 0.30, height: 0.84),
                    shape: .rounded(cornerFraction: 0.03),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: CompositeRect(x: 0.35, y: 0.08, width: 0.62, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 2
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "background",
                        role: .background,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fill,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: CompositeRect(x: 0.05, y: 0.04, width: 0.90, height: 0.36),
                        shape: .rounded(cornerFraction: 0.03),
                        fit: .fill,
                        hasShadow: true,
                        zOrder: 1
                    ),
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: CompositeRect(x: 0.05, y: 0.43, width: 0.90, height: 0.53),
                        shape: .rounded(cornerFraction: 0.025),
                        fit: .fit,
                        hasShadow: true,
                        zOrder: 2
                    ),
                ],
            ]
        ),

        // 4. Screen: Focus fills the frame. Camera is a small circle in a corner.
        CompositeLayout(
            id: "screen",
            name: "Screen",
            number: 4,
            slots: [
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fit,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: CompositeRect(x: 0.81, y: 0.72, width: 0.16, height: 0.24),
                    shape: .circle,
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fit,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: CompositeRect(x: 0.64, y: 0.78, width: 0.31, height: 0.18),
                        shape: .circle,
                        fit: .fill,
                        hasShadow: true,
                        zOrder: 1
                    ),
                ],
            ]
        ),

        // 5. Picture in picture: Focus fills the frame. Camera is a rounded rectangle at bottom right.
        CompositeLayout(
            id: "picture-in-picture",
            name: "Picture in Picture",
            number: 5,
            slots: [
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fit,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: CompositeRect(x: 0.73, y: 0.69, width: 0.24, height: 0.26),
                    shape: .rounded(cornerFraction: 0.05),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fit,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: CompositeRect(x: 0.58, y: 0.72, width: 0.37, height: 0.23),
                        shape: .rounded(cornerFraction: 0.05),
                        fit: .fill,
                        hasShadow: true,
                        zOrder: 1
                    ),
                ],
            ]
        ),

        // 6. Camera: Camera fills the frame, for introductions and asides.
        CompositeLayout(
            id: "camera",
            name: "Camera",
            number: 6,
            slots: [
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
            ]
        ),

        // 7. Camera with panel: Camera fills the frame. Focus is a panel on one side (lower half on portrait).
        CompositeLayout(
            id: "camera-panel",
            name: "Camera with Panel",
            number: 7,
            slots: [
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: CompositeRect(x: 0.52, y: 0.08, width: 0.44, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fill,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: CompositeRect(x: 0.06, y: 0.52, width: 0.88, height: 0.42),
                        shape: .rounded(cornerFraction: 0.025),
                        fit: .fit,
                        hasShadow: true,
                        zOrder: 1
                    ),
                ],
            ]
        ),

        // 8. Two up: Focus and Secondary at equal size over Background (stacked equal halves on portrait).
        CompositeLayout(
            id: "two-up",
            name: "Two Up",
            number: 8,
            slots: [
                CompositeSlot(
                    id: "background",
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    id: "focus",
                    role: .focus,
                    frame: CompositeRect(x: 0.03, y: 0.08, width: 0.455, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    id: "secondary",
                    role: .secondary,
                    frame: CompositeRect(x: 0.515, y: 0.08, width: 0.455, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 2
                ),
            ],
            aspectVariants: [
                .portrait: [
                    CompositeSlot(
                        id: "background",
                        role: .background,
                        frame: .full,
                        shape: .rectangle,
                        fit: .fill,
                        hasShadow: false,
                        zOrder: 0
                    ),
                    CompositeSlot(
                        id: "focus",
                        role: .focus,
                        frame: CompositeRect(x: 0.05, y: 0.05, width: 0.90, height: 0.43),
                        shape: .rounded(cornerFraction: 0.025),
                        fit: .fit,
                        hasShadow: true,
                        zOrder: 1
                    ),
                    CompositeSlot(
                        id: "secondary",
                        role: .secondary,
                        frame: CompositeRect(x: 0.05, y: 0.52, width: 0.90, height: 0.43),
                        shape: .rounded(cornerFraction: 0.025),
                        fit: .fit,
                        hasShadow: true,
                        zOrder: 2
                    ),
                ],
            ]
        ),

        // 9. Title card: A card template and text.
        CompositeLayout(
            id: "title-card",
            name: "Title Card",
            number: 9,
            slots: [
                CompositeSlot(
                    id: "card",
                    role: .card,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
            ]
        ),
    ]
}

// MARK: - Interactive Layout Studio Geometry (Quick Resizes, 8-Point Handles & Snap Guides)

/// Canvas corner used by quarter-corner and Picture-in-Picture quick-resize presets.
public enum CompositeCorner: String, Codable, CaseIterable, Hashable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// Picture-in-Picture preset size tier.
public enum CompositePiPSize: String, Codable, CaseIterable, Hashable, Sendable {
    case small
    case medium
    case large
}

/// Studio right-click & toolbar quick-resize actions computing normalized `CompositeRect`s.
public enum CompositeQuickResizePreset: Hashable, Sendable {
    case fillCanvas
    case fitInsideCanvas(marginFraction: Double = 0.04)
    case halfLeft
    case halfRight
    case topHalf
    case bottomHalf
    case leftThird
    case rightTwoThirds
    case quarterCorner(CompositeCorner)
    case pip(CompositePiPSize, CompositeCorner)
    case centerHorizontally
    case centerVertically
    case matchSourceAspect(sourceSize: CGSize)
}

/// One of the 8 direct-manipulation resize handles around a selected layout part.
public enum CompositeResizeHandle: String, Codable, CaseIterable, Hashable, Sendable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left

    public var affectsLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    public var affectsRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    public var affectsTop: Bool { self == .topLeft || self == .top || self == .topRight }
    public var affectsBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
    public var isCorner: Bool { (affectsLeft || affectsRight) && (affectsTop || affectsBottom) }
}

/// A magnetic alignment guide line on the normalized `0...1` layout canvas.
public struct CompositeSnapGuide: Equatable, Hashable, Sendable {
    public enum Axis: String, Codable, Hashable, Sendable {
        case vertical
        case horizontal
    }

    public enum Kind: String, Codable, Hashable, Sendable {
        case canvasEdge
        case canvasCenter
        case ruleOfThirds
        case quarter
        case safeMargin
        case siblingEdge
        case siblingCenter
    }

    public let axis: Axis
    /// Normalized position along `axis` (`0...1`: x for `.vertical`, y for `.horizontal`).
    public let position: Double
    public let kind: Kind

    public init(axis: Axis, position: Double, kind: Kind) {
        self.axis = axis
        self.position = position
        self.kind = kind
    }
}

/// Pure geometry helpers for interactive Layout Studio positioning, resizing, and magnetic snapping.
public enum CompositeLayoutGeometry {
    /// Minimum normalized width/height fraction permitted during interactive clamping/resizing.
    public static let minimumFraction: Double = 0.04

    /// Clamps `rect` cleanly into normalized `[0, 1] × [0, 1]` bounds with width/height at least `minSize`.
    public static func clamped(
        _ rect: CompositeRect,
        minSize: Double = minimumFraction
    ) -> CompositeRect {
        let minDim = min(1.0, max(1e-4, minSize.isFinite ? minSize : minimumFraction))
        let rawW = rect.width.isFinite ? rect.width : minDim
        let rawH = rect.height.isFinite ? rect.height : minDim
        let w = min(1.0, max(minDim, rawW))
        let h = min(1.0, max(minDim, rawH))
        let rawX = rect.x.isFinite ? rect.x : 0
        let rawY = rect.y.isFinite ? rect.y : 0
        let x = min(max(0.0, rawX), max(0.0, 1.0 - w))
        let y = min(max(0.0, rawY), max(0.0, 1.0 - h))
        return CompositeRect(x: x, y: y, width: w, height: h)
    }

    /// Computes the normalized `CompositeRect` for a quick-resize preset on `canvasSize`.
    public static func rect(
        for preset: CompositeQuickResizePreset,
        currentFrame: CompositeRect,
        canvasSize: CGSize = CGSize(width: 1920, height: 1080),
        safeMarginFraction: Double = 0.03
    ) -> CompositeRect {
        let canvasW = (canvasSize.width.isFinite && canvasSize.width > 0) ? Double(canvasSize.width) : 1920.0
        let canvasH = (canvasSize.height.isFinite && canvasSize.height > 0) ? Double(canvasSize.height) : 1080.0
        let margin = min(0.20, max(0.0, safeMarginFraction.isFinite ? safeMarginFraction : 0.03))

        switch preset {
        case .fillCanvas:
            return .full

        case let .fitInsideCanvas(marginFraction):
            let m = min(0.25, max(0.0, marginFraction.isFinite ? marginFraction : 0.04))
            return CompositeRect(x: m, y: m, width: 1.0 - 2.0 * m, height: 1.0 - 2.0 * m)

        case .halfLeft:
            return CompositeRect(x: 0, y: 0, width: 0.5, height: 1.0)

        case .halfRight:
            return CompositeRect(x: 0.5, y: 0, width: 0.5, height: 1.0)

        case .topHalf:
            return CompositeRect(x: 0, y: 0, width: 1.0, height: 0.5)

        case .bottomHalf:
            return CompositeRect(x: 0, y: 0.5, width: 1.0, height: 0.5)

        case .leftThird:
            return CompositeRect(x: 0, y: 0, width: 1.0 / 3.0, height: 1.0)

        case .rightTwoThirds:
            return CompositeRect(x: 1.0 / 3.0, y: 0, width: 2.0 / 3.0, height: 1.0)

        case let .quarterCorner(corner):
            switch corner {
            case .topLeft:
                return CompositeRect(x: 0, y: 0, width: 0.5, height: 0.5)
            case .topRight:
                return CompositeRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
            case .bottomLeft:
                return CompositeRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
            case .bottomRight:
                return CompositeRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
            }

        case let .pip(size, corner):
            let minDim = min(canvasW, canvasH)
            let widthFactor: Double
            switch size {
            case .small: widthFactor = 0.32
            case .medium: widthFactor = 0.42
            case .large: widthFactor = 0.52
            }
            let targetPixelW = min(canvasW * (1.0 - 2.0 * margin), minDim * widthFactor)
            let targetPixelH = min(canvasH * (1.0 - 2.0 * margin), targetPixelW * (9.0 / 16.0))
            let w = min(1.0 - 2.0 * margin, max(minimumFraction, targetPixelW / canvasW))
            let h = min(1.0 - 2.0 * margin, max(minimumFraction, targetPixelH / canvasH))
            let x: Double
            let y: Double
            switch corner {
            case .topLeft:
                x = margin
                y = margin
            case .topRight:
                x = max(margin, 1.0 - margin - w)
                y = margin
            case .bottomLeft:
                x = margin
                y = max(margin, 1.0 - margin - h)
            case .bottomRight:
                x = max(margin, 1.0 - margin - w)
                y = max(margin, 1.0 - margin - h)
            }
            return clamped(CompositeRect(x: x, y: y, width: w, height: h))

        case .centerHorizontally:
            let base = clamped(currentFrame)
            return clamped(CompositeRect(x: (1.0 - base.width) * 0.5, y: base.y, width: base.width, height: base.height))

        case .centerVertically:
            let base = clamped(currentFrame)
            return clamped(CompositeRect(x: base.x, y: (1.0 - base.height) * 0.5, width: base.width, height: base.height))

        case let .matchSourceAspect(sourceSize):
            guard sourceSize.width.isFinite, sourceSize.height.isFinite,
                  sourceSize.width > 0, sourceSize.height > 0 else {
                return clamped(currentFrame)
            }
            let base = clamped(currentFrame)
            let curPixelW = base.width * canvasW
            let curPixelH = base.height * canvasH
            let targetAspect = Double(sourceSize.width) / Double(sourceSize.height)
            let newPixelW: Double
            let newPixelH: Double
            if curPixelW / max(1e-6, curPixelH) > targetAspect {
                newPixelH = curPixelH
                newPixelW = curPixelH * targetAspect
            } else {
                newPixelW = curPixelW
                newPixelH = curPixelW / targetAspect
            }
            let w = min(1.0, max(minimumFraction, newPixelW / canvasW))
            let h = min(1.0, max(minimumFraction, newPixelH / canvasH))
            let cx = base.x + base.width * 0.5
            let cy = base.y + base.height * 0.5
            return clamped(CompositeRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h))
        }
    }

    /// Computes a resized normalized frame from dragging one of the 8 `CompositeResizeHandle` points
    /// by normalized `(deltaX, deltaY)` on `canvasSize`, supporting optional aspect-ratio locking and
    /// symmetric center scaling.
    public static func resize(
        frame: CompositeRect,
        handle: CompositeResizeHandle,
        deltaX: Double,
        deltaY: Double,
        canvasSize: CGSize = CGSize(width: 1920, height: 1080),
        lockAspect: Bool = false,
        symmetricAroundCenter: Bool = false,
        minFraction: Double = minimumFraction
    ) -> CompositeRect {
        let minDim = min(1.0, max(1e-4, minFraction.isFinite ? minFraction : minimumFraction))
        let base = clamped(frame, minSize: minDim)
        let dx = deltaX.isFinite ? deltaX : 0
        let dy = deltaY.isFinite ? deltaY : 0
        let canvasW = (canvasSize.width.isFinite && canvasSize.width > 0) ? Double(canvasSize.width) : 1920.0
        let canvasH = (canvasSize.height.isFinite && canvasSize.height > 0) ? Double(canvasSize.height) : 1080.0

        let origLeft = base.x
        let origRight = base.x + base.width
        let origTop = base.y
        let origBottom = base.y + base.height
        let cx = (origLeft + origRight) * 0.5
        let cy = (origTop + origBottom) * 0.5
        let pixelAspect = (base.width * canvasW) / max(1e-6, base.height * canvasH)

        if symmetricAroundCenter {
            var halfW = base.width * 0.5
            var halfH = base.height * 0.5
            if handle.affectsLeft {
                halfW = max(minDim * 0.5, halfW - dx)
            } else if handle.affectsRight {
                halfW = max(minDim * 0.5, halfW + dx)
            }
            if handle.affectsTop {
                halfH = max(minDim * 0.5, halfH - dy)
            } else if handle.affectsBottom {
                halfH = max(minDim * 0.5, halfH + dy)
            }

            if lockAspect {
                let candidateW = halfW * 2.0
                let candidateH = halfH * 2.0
                let useWidthDriver: Bool
                if handle.isCorner {
                    useWidthDriver = abs(dx * canvasW) >= abs(dy * canvasH)
                } else {
                    useWidthDriver = handle.affectsLeft || handle.affectsRight
                }
                if useWidthDriver {
                    halfH = ((candidateW * canvasW) / pixelAspect) / canvasH * 0.5
                } else {
                    halfW = ((candidateH * canvasH) * pixelAspect) / canvasW * 0.5
                }
                let maxHalfW = min(cx, 1.0 - cx)
                let maxHalfH = min(cy, 1.0 - cy)
                let scaleDown = min(
                    1.0,
                    maxHalfW / max(1e-9, halfW),
                    maxHalfH / max(1e-9, halfH)
                )
                halfW *= scaleDown
                halfH *= scaleDown
            } else {
                halfW = min(halfW, min(cx, 1.0 - cx))
                halfH = min(halfH, min(cy, 1.0 - cy))
            }

            let w = max(minDim, halfW * 2.0)
            let h = max(minDim, halfH * 2.0)
            return clamped(CompositeRect(x: cx - w * 0.5, y: cy - h * 0.5, width: w, height: h), minSize: minDim)
        }

        if !lockAspect {
            var left = origLeft
            var right = origRight
            var top = origTop
            var bottom = origBottom

            if handle.affectsLeft {
                left = min(origRight - minDim, max(0.0, origLeft + dx))
            }
            if handle.affectsRight {
                right = max(origLeft + minDim, min(1.0, origRight + dx))
            }
            if handle.affectsTop {
                top = min(origBottom - minDim, max(0.0, origTop + dy))
            }
            if handle.affectsBottom {
                bottom = max(origTop + minDim, min(1.0, origBottom + dy))
            }
            return clamped(
                CompositeRect(x: left, y: top, width: right - left, height: bottom - top),
                minSize: minDim
            )
        }

        // Aspect-locked non-symmetric resize
        if handle.isCorner {
            let anchorX = handle.affectsLeft ? origRight : origLeft
            let anchorY = handle.affectsTop ? origBottom : origTop
            let maxW = handle.affectsLeft ? anchorX : (1.0 - anchorX)
            let maxH = handle.affectsTop ? anchorY : (1.0 - anchorY)

            let rawW = handle.affectsLeft ? (origRight - (origLeft + dx)) : ((origRight + dx) - origLeft)
            let rawH = handle.affectsTop ? (origBottom - (origTop + dy)) : ((origBottom + dy) - origTop)

            var w: Double
            var h: Double
            if abs(dx * canvasW) >= abs(dy * canvasH) {
                w = max(minDim, rawW)
                h = ((w * canvasW) / pixelAspect) / canvasH
            } else {
                h = max(minDim, rawH)
                w = ((h * canvasH) * pixelAspect) / canvasW
            }

            // Enforce minimum size along both axes while keeping pixelAspect
            if w < minDim {
                w = minDim
                h = ((w * canvasW) / pixelAspect) / canvasH
            }
            if h < minDim {
                h = minDim
                w = ((h * canvasH) * pixelAspect) / canvasW
            }

            // Scale down uniformly if either dimension exceeds available room from anchor
            let fitScale = min(1.0, maxW / max(1e-9, w), maxH / max(1e-9, h))
            w *= fitScale
            h *= fitScale

            let left = handle.affectsLeft ? (anchorX - w) : anchorX
            let top = handle.affectsTop ? (anchorY - h) : anchorY
            return clamped(CompositeRect(x: left, y: top, width: w, height: h), minSize: minDim)
        }

        if handle.affectsLeft || handle.affectsRight {
            let anchorX = handle.affectsLeft ? origRight : origLeft
            let maxW = handle.affectsLeft ? anchorX : (1.0 - anchorX)
            let maxH = 2.0 * min(cy, 1.0 - cy)
            let rawW = handle.affectsLeft ? (origRight - (origLeft + dx)) : ((origRight + dx) - origLeft)
            var w = max(minDim, rawW)
            var h = ((w * canvasW) / pixelAspect) / canvasH
            let fitScale = min(1.0, maxW / max(1e-9, w), maxH / max(1e-9, h))
            w *= fitScale
            h *= fitScale
            let left = handle.affectsLeft ? (anchorX - w) : anchorX
            return clamped(CompositeRect(x: left, y: cy - h * 0.5, width: w, height: h), minSize: minDim)
        } else {
            let anchorY = handle.affectsTop ? origBottom : origTop
            let maxH = handle.affectsTop ? anchorY : (1.0 - anchorY)
            let maxW = 2.0 * min(cx, 1.0 - cx)
            let rawH = handle.affectsTop ? (origBottom - (origTop + dy)) : ((origBottom + dy) - origTop)
            var h = max(minDim, rawH)
            var w = ((h * canvasH) * pixelAspect) / canvasW
            let fitScale = min(1.0, maxW / max(1e-9, w), maxH / max(1e-9, h))
            w *= fitScale
            h *= fitScale
            let top = handle.affectsTop ? (anchorY - h) : anchorY
            return clamped(CompositeRect(x: cx - w * 0.5, y: top, width: w, height: h), minSize: minDim)
        }
    }

    /// Builds the full set of magnetic snap guides for `canvasSize` and `siblingFrames`:
    /// canvas edges, center (`0.5`), quarters (`0.25`, `0.75`), rule of thirds (`1/3`, `2/3`),
    /// `16 px` / `32 px` safe margins, and sibling slot edges & centers.
    public static func snapGuides(
        canvasSize: CGSize = CGSize(width: 1920, height: 1080),
        siblingFrames: [CompositeRect] = []
    ) -> [CompositeSnapGuide] {
        var guides: [CompositeSnapGuide] = [
            // Vertical canvas guides
            CompositeSnapGuide(axis: .vertical, position: 0.0, kind: .canvasEdge),
            CompositeSnapGuide(axis: .vertical, position: 0.25, kind: .quarter),
            CompositeSnapGuide(axis: .vertical, position: 1.0 / 3.0, kind: .ruleOfThirds),
            CompositeSnapGuide(axis: .vertical, position: 0.5, kind: .canvasCenter),
            CompositeSnapGuide(axis: .vertical, position: 2.0 / 3.0, kind: .ruleOfThirds),
            CompositeSnapGuide(axis: .vertical, position: 0.75, kind: .quarter),
            CompositeSnapGuide(axis: .vertical, position: 1.0, kind: .canvasEdge),
            // Horizontal canvas guides
            CompositeSnapGuide(axis: .horizontal, position: 0.0, kind: .canvasEdge),
            CompositeSnapGuide(axis: .horizontal, position: 0.25, kind: .quarter),
            CompositeSnapGuide(axis: .horizontal, position: 1.0 / 3.0, kind: .ruleOfThirds),
            CompositeSnapGuide(axis: .horizontal, position: 0.5, kind: .canvasCenter),
            CompositeSnapGuide(axis: .horizontal, position: 2.0 / 3.0, kind: .ruleOfThirds),
            CompositeSnapGuide(axis: .horizontal, position: 0.75, kind: .quarter),
            CompositeSnapGuide(axis: .horizontal, position: 1.0, kind: .canvasEdge),
        ]

        let canvasW = (canvasSize.width.isFinite && canvasSize.width > 0) ? Double(canvasSize.width) : 0
        let canvasH = (canvasSize.height.isFinite && canvasSize.height > 0) ? Double(canvasSize.height) : 0
        for px in [16.0, 32.0] {
            if canvasW > px * 2.5 {
                let fracX = px / canvasW
                guides.append(CompositeSnapGuide(axis: .vertical, position: fracX, kind: .safeMargin))
                guides.append(CompositeSnapGuide(axis: .vertical, position: 1.0 - fracX, kind: .safeMargin))
            }
            if canvasH > px * 2.5 {
                let fracY = px / canvasH
                guides.append(CompositeSnapGuide(axis: .horizontal, position: fracY, kind: .safeMargin))
                guides.append(CompositeSnapGuide(axis: .horizontal, position: 1.0 - fracY, kind: .safeMargin))
            }
        }

        for sibling in siblingFrames {
            let s = clamped(sibling)
            guides.append(CompositeSnapGuide(axis: .vertical, position: s.x, kind: .siblingEdge))
            guides.append(CompositeSnapGuide(axis: .vertical, position: s.x + s.width * 0.5, kind: .siblingCenter))
            guides.append(CompositeSnapGuide(axis: .vertical, position: s.x + s.width, kind: .siblingEdge))
            guides.append(CompositeSnapGuide(axis: .horizontal, position: s.y, kind: .siblingEdge))
            guides.append(CompositeSnapGuide(axis: .horizontal, position: s.y + s.height * 0.5, kind: .siblingCenter))
            guides.append(CompositeSnapGuide(axis: .horizontal, position: s.y + s.height, kind: .siblingEdge))
        }

        return guides
    }

    /// Snaps a dragged `frame` (preserving width and height) to the nearest vertical & horizontal guides
    /// within `thresholdFraction` and returns both the snapped frame and matched active guides.
    public static func snapToFrame(
        _ frame: CompositeRect,
        canvasSize: CGSize = CGSize(width: 1920, height: 1080),
        siblingFrames: [CompositeRect] = [],
        thresholdFraction: Double = 0.012
    ) -> (frame: CompositeRect, activeGuides: [CompositeSnapGuide]) {
        var result = clamped(frame)
        let threshold = max(0, thresholdFraction.isFinite ? thresholdFraction : 0.012)
        guard threshold > 0 else { return (result, []) }

        let allGuides = snapGuides(canvasSize: canvasSize, siblingFrames: siblingFrames)
        var active: [CompositeSnapGuide] = []

        // Best vertical snap across left, center, right
        let xAnchors: [(value: Double, apply: (Double) -> Double)] = [
            (result.x, { $0 }),
            (result.x + result.width * 0.5, { $0 - result.width * 0.5 }),
            (result.x + result.width, { $0 - result.width }),
        ]
        var bestXDist = threshold
        var bestXSnap: (newX: Double, guide: CompositeSnapGuide)?
        for guide in allGuides where guide.axis == .vertical {
            for anchor in xAnchors {
                let dist = abs(anchor.value - guide.position)
                if dist < bestXDist {
                    let candidateX = anchor.apply(guide.position)
                    if candidateX >= -1e-9 && candidateX + result.width <= 1.0 + 1e-9 {
                        bestXDist = dist
                        bestXSnap = (candidateX, guide)
                    }
                }
            }
        }
        if let snapX = bestXSnap {
            result.x = min(max(0.0, snapX.newX), max(0.0, 1.0 - result.width))
            active.append(snapX.guide)
        }

        // Best horizontal snap across top, center, bottom
        let yAnchors: [(value: Double, apply: (Double) -> Double)] = [
            (result.y, { $0 }),
            (result.y + result.height * 0.5, { $0 - result.height * 0.5 }),
            (result.y + result.height, { $0 - result.height }),
        ]
        var bestYDist = threshold
        var bestYSnap: (newY: Double, guide: CompositeSnapGuide)?
        for guide in allGuides where guide.axis == .horizontal {
            for anchor in yAnchors {
                let dist = abs(anchor.value - guide.position)
                if dist < bestYDist {
                    let candidateY = anchor.apply(guide.position)
                    if candidateY >= -1e-9 && candidateY + result.height <= 1.0 + 1e-9 {
                        bestYDist = dist
                        bestYSnap = (candidateY, guide)
                    }
                }
            }
        }
        if let snapY = bestYSnap {
            result.y = min(max(0.0, snapY.newY), max(0.0, 1.0 - result.height))
            active.append(snapY.guide)
        }

        return (clamped(result), active)
    }

    /// Snaps the active moving edge(s) of a handle resize against magnetic guides within `thresholdFraction`.
    public static func snapResize(
        _ frame: CompositeRect,
        handle: CompositeResizeHandle,
        canvasSize: CGSize = CGSize(width: 1920, height: 1080),
        siblingFrames: [CompositeRect] = [],
        thresholdFraction: Double = 0.012,
        minFraction: Double = minimumFraction
    ) -> (frame: CompositeRect, activeGuides: [CompositeSnapGuide]) {
        let minDim = min(1.0, max(1e-4, minFraction.isFinite ? minFraction : minimumFraction))
        let base = clamped(frame, minSize: minDim)
        let threshold = max(0, thresholdFraction.isFinite ? thresholdFraction : 0.012)
        guard threshold > 0 else { return (base, []) }

        let allGuides = snapGuides(canvasSize: canvasSize, siblingFrames: siblingFrames)
        var left = base.x
        var right = base.x + base.width
        var top = base.y
        var bottom = base.y + base.height
        var active: [CompositeSnapGuide] = []

        if handle.affectsLeft {
            var bestDist = threshold
            var bestGuide: CompositeSnapGuide?
            for guide in allGuides where guide.axis == .vertical {
                let dist = abs(left - guide.position)
                if dist < bestDist && right - guide.position >= minDim - 1e-9 {
                    bestDist = dist
                    bestGuide = guide
                }
            }
            if let guide = bestGuide {
                left = max(0.0, min(right - minDim, guide.position))
                active.append(guide)
            }
        } else if handle.affectsRight {
            var bestDist = threshold
            var bestGuide: CompositeSnapGuide?
            for guide in allGuides where guide.axis == .vertical {
                let dist = abs(right - guide.position)
                if dist < bestDist && guide.position - left >= minDim - 1e-9 {
                    bestDist = dist
                    bestGuide = guide
                }
            }
            if let guide = bestGuide {
                right = min(1.0, max(left + minDim, guide.position))
                active.append(guide)
            }
        }

        if handle.affectsTop {
            var bestDist = threshold
            var bestGuide: CompositeSnapGuide?
            for guide in allGuides where guide.axis == .horizontal {
                let dist = abs(top - guide.position)
                if dist < bestDist && bottom - guide.position >= minDim - 1e-9 {
                    bestDist = dist
                    bestGuide = guide
                }
            }
            if let guide = bestGuide {
                top = max(0.0, min(bottom - minDim, guide.position))
                active.append(guide)
            }
        } else if handle.affectsBottom {
            var bestDist = threshold
            var bestGuide: CompositeSnapGuide?
            for guide in allGuides where guide.axis == .horizontal {
                let dist = abs(bottom - guide.position)
                if dist < bestDist && guide.position - top >= minDim - 1e-9 {
                    bestDist = dist
                    bestGuide = guide
                }
            }
            if let guide = bestGuide {
                bottom = min(1.0, max(top + minDim, guide.position))
                active.append(guide)
            }
        }

        return (
            clamped(CompositeRect(x: left, y: top, width: right - left, height: bottom - top), minSize: minDim),
            active
        )
    }
}
