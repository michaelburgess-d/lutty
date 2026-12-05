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

/// Normalized rectangle expressed as fractions of the canvas (`0...1` along each axis).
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

/// Single placement slot in a Composite layout template.
public struct CompositeSlot: Codable, Hashable, Sendable {
    public var role: CompositeSlotRole
    public var frame: CompositeRect
    public var shape: CompositeSlotShape
    public var fit: CompositeSlotFit
    public var hasShadow: Bool
    public var zOrder: Int

    public init(
        role: CompositeSlotRole,
        frame: CompositeRect,
        shape: CompositeSlotShape = .rectangle,
        fit: CompositeSlotFit = .fill,
        hasShadow: Bool = false,
        zOrder: Int = 0
    ) {
        self.role = role
        self.frame = frame
        self.shape = shape
        self.fit = fit
        self.hasShadow = hasShadow
        self.zOrder = zOrder
    }
}

/// Layout template describing where sources sit on the Composite canvas.
public struct CompositeLayout: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var number: Int
    public var slots: [CompositeSlot]

    public init(id: String, name: String, number: Int, slots: [CompositeSlot]) {
        self.id = id
        self.name = name
        self.number = number
        self.slots = slots
    }

    /// Resolves each slot's normalized frame into canvas pixel coordinates, sorted deterministically by
    /// `zOrder` with original slot index as tiebreaker when two slots share the same `zOrder`.
    /// Circular slots always resolve to a square `CGRect` centered within the slot's fractional box
    /// so circles remain circular at any canvas aspect ratio (16:9, 9:16, 1:1).
    public func resolvedFrames(canvasWidth: Double, canvasHeight: Double) -> [(CompositeSlot, CGRect)] {
        let orderedSlots = slots.enumerated()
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
        return orderedSlots
            .map { slot in
                let rawX = slot.frame.x * canvasWidth
                let rawY = slot.frame.y * canvasHeight
                let rawWidth = max(0, slot.frame.width * canvasWidth)
                let rawHeight = max(0, slot.frame.height * canvasHeight)

                let rect: CGRect
                switch slot.shape {
                case .circle:
                    let diameter = min(rawWidth, rawHeight)
                    let centerX = rawX + rawWidth * 0.5
                    let centerY = rawY + rawHeight * 0.5
                    rect = CGRect(
                        x: centerX - diameter * 0.5,
                        y: centerY - diameter * 0.5,
                        width: diameter,
                        height: diameter
                    )
                case .rectangle, .rounded:
                    rect = CGRect(x: rawX, y: rawY, width: rawWidth, height: rawHeight)
                }
                return (slot, rect)
            }
    }

    /// Look up one of the nine built-in Composite layouts by identifier.
    public static func builtIn(id: String) -> CompositeLayout? {
        builtIn.first { $0.id == id }
    }

    /// The nine built-in Composite layouts (keys 1–9).
    public static let builtIn: [CompositeLayout] = [
        // 1. Presenter: Background fills the frame. Focus sits in a large central panel with rounded corners and shadow. Camera is a circle at top left.
        CompositeLayout(
            id: "presenter",
            name: "Presenter",
            number: 1,
            slots: [
                CompositeSlot(
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .focus,
                    frame: CompositeRect(x: 0.14, y: 0.08, width: 0.80, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    role: .camera,
                    frame: CompositeRect(x: 0.03, y: 0.04, width: 0.20, height: 0.35),
                    shape: .circle,
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 2
                ),
            ]
        ),

        // 2. Presenter with thumbnail: As Presenter, plus Secondary as a small rounded square in a corner.
        CompositeLayout(
            id: "presenter-thumbnail",
            name: "Presenter with Thumbnail",
            number: 2,
            slots: [
                CompositeSlot(
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .focus,
                    frame: CompositeRect(x: 0.14, y: 0.08, width: 0.80, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    role: .secondary,
                    frame: CompositeRect(x: 0.03, y: 0.66, width: 0.18, height: 0.26),
                    shape: .rounded(cornerFraction: 0.04),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 2
                ),
                CompositeSlot(
                    role: .camera,
                    frame: CompositeRect(x: 0.03, y: 0.04, width: 0.20, height: 0.35),
                    shape: .circle,
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 3
                ),
            ]
        ),

        // 3. Side by side: Camera on one third, Focus on two thirds, over Background.
        CompositeLayout(
            id: "side-by-side",
            name: "Side by Side",
            number: 3,
            slots: [
                CompositeSlot(
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .camera,
                    frame: CompositeRect(x: 0.03, y: 0.08, width: 0.30, height: 0.84),
                    shape: .rounded(cornerFraction: 0.03),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    role: .focus,
                    frame: CompositeRect(x: 0.35, y: 0.08, width: 0.62, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 2
                ),
            ]
        ),

        // 4. Screen: Focus fills the frame. Camera is a small circle in a corner.
        CompositeLayout(
            id: "screen",
            name: "Screen",
            number: 4,
            slots: [
                CompositeSlot(
                    role: .focus,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fit,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .camera,
                    frame: CompositeRect(x: 0.81, y: 0.72, width: 0.16, height: 0.24),
                    shape: .circle,
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1
                ),
            ]
        ),

        // 5. Picture in picture: Focus fills the frame. Camera is a rounded rectangle at bottom right.
        CompositeLayout(
            id: "picture-in-picture",
            name: "Picture in Picture",
            number: 5,
            slots: [
                CompositeSlot(
                    role: .focus,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fit,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .camera,
                    frame: CompositeRect(x: 0.73, y: 0.69, width: 0.24, height: 0.26),
                    shape: .rounded(cornerFraction: 0.05),
                    fit: .fill,
                    hasShadow: true,
                    zOrder: 1
                ),
            ]
        ),

        // 6. Camera: Camera fills the frame, for introductions and asides.
        CompositeLayout(
            id: "camera",
            name: "Camera",
            number: 6,
            slots: [
                CompositeSlot(
                    role: .camera,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
            ]
        ),

        // 7. Camera with panel: Camera fills the frame. Focus is a panel on one side.
        CompositeLayout(
            id: "camera-panel",
            name: "Camera with Panel",
            number: 7,
            slots: [
                CompositeSlot(
                    role: .camera,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .focus,
                    frame: CompositeRect(x: 0.52, y: 0.08, width: 0.44, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
            ]
        ),

        // 8. Two up: Focus and Secondary at equal size over Background.
        CompositeLayout(
            id: "two-up",
            name: "Two Up",
            number: 8,
            slots: [
                CompositeSlot(
                    role: .background,
                    frame: .full,
                    shape: .rectangle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 0
                ),
                CompositeSlot(
                    role: .focus,
                    frame: CompositeRect(x: 0.03, y: 0.08, width: 0.455, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 1
                ),
                CompositeSlot(
                    role: .secondary,
                    frame: CompositeRect(x: 0.515, y: 0.08, width: 0.455, height: 0.84),
                    shape: .rounded(cornerFraction: 0.025),
                    fit: .fit,
                    hasShadow: true,
                    zOrder: 2
                ),
            ]
        ),

        // 9. Title card: A card template and text.
        CompositeLayout(
            id: "title-card",
            name: "Title Card",
            number: 9,
            slots: [
                CompositeSlot(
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
