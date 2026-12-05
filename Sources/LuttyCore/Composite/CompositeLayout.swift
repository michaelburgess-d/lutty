import CoreGraphics
import Foundation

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

/// Mask shape applied to a Composite slot.
public enum CompositeSlotShape: Codable, Hashable, Sendable {
    case rectangle
    case rounded(cornerFraction: Double)
    case circle

    private enum CodingKeys: String, CodingKey {
        case kind
        case cornerFraction
    }

    private enum Kind: String, Codable {
        case rectangle
        case rounded
        case circle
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
        anchor: CompositeSlotAnchor? = nil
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
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case frame
        case shape
        case fit
        case hasShadow
        case zOrder
        case border
        case shadow
        case isMirrored
        case anchor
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
        self.zOrder = try container.decodeIfPresent(Int.self, forKey: .zOrder) ?? 0
        self.border = try container.decodeIfPresent(CompositeSlotBorder.self, forKey: .border)
        self.shadow = try container.decodeIfPresent(CompositeSlotShadow.self, forKey: .shadow)
        self.isMirrored = try container.decodeIfPresent(Bool.self, forKey: .isMirrored) ?? false
        self.anchor = try container.decodeIfPresent(CompositeSlotAnchor.self, forKey: .anchor)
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

    public init(
        id: String,
        name: String,
        number: Int,
        slots: [CompositeSlot],
        aspectVariants: [CompositeAspectClass: [CompositeSlot]]? = nil
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.slots = slots
        self.aspectVariants = aspectVariants
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case number
        case slots
        case aspectVariants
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
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(number, forKey: .number)
        try container.encode(slots, forKey: .slots)
        try container.encodeIfPresent(aspectVariants, forKey: .aspectVariants)
    }

    /// Validates layout metadata, slot identifiers (non-empty and unique per slot list),
    /// finite non-negative rects, shapes, and optional compositor properties.
    public func validate() throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CompositeLayoutValidationError.emptyLayoutID
        }
        try Self.validateSlotList(slots, scope: "default slots")
        if let aspectVariants {
            for aspect in CompositeAspectClass.allCases {
                if let variantSlots = aspectVariants[aspect] {
                    try Self.validateSlotList(variantSlots, scope: "aspect variant '\(aspect.rawValue)'")
                }
            }
        }
    }

    private static func validateSlotList(_ slotList: [CompositeSlot], scope: String) throws {
        var seenIDs: Set<String> = []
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
            if case let .rounded(cornerFraction) = slot.shape {
                guard cornerFraction.isFinite, cornerFraction >= 0 else {
                    throw CompositeLayoutValidationError.invalidShape(
                        slotID: slot.id,
                        scope: scope,
                        detail: "cornerFraction must be finite and non-negative."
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

        let maxCanvasX = floor(canvasWidth)
        let maxCanvasY = floor(canvasHeight)

        return orderedSlots.map { slot in
            let rawX = slot.frame.x * canvasWidth
            let rawY = slot.frame.y * canvasHeight
            let rawWidth = max(0, slot.frame.width * canvasWidth)
            let rawHeight = max(0, slot.frame.height * canvasHeight)

            let topLeftRect: CGRect
            switch slot.shape {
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
            case .rectangle, .rounded:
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

            let resolvedRect: CGRect
            switch origin {
            case .topLeft:
                resolvedRect = topLeftRect
            case .bottomLeft:
                resolvedRect = PictureFit.flipped(topLeftRect, height: CGFloat(canvasHeight))
            }
            return (slot, resolvedRect)
        }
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
