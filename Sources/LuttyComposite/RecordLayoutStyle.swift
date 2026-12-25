#if canImport(AppKit)
import AppKit
#endif
import CoreGraphics
@preconcurrency import CoreImage
import CoreText
import CryptoKit
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

// MARK: - Visual Border & Backdrop Types

/// Alpha-cutout visual border overlay attached to a `CompositeSlot` or `CompositeOverlayPart`.
///
/// The border graphic (either a built-in procedural `assetID` or a user-imported transparent PNG/HEIC/WebP/SVG
/// at `relativePath`) is composited **above** the clipped slot content so live video shows cleanly through
/// transparent (`alpha == 0`) interior cutout regions.
public struct VisualBorderSpec: Codable, Hashable, Sendable {
    public static let insetRange: ClosedRange<Double> = -0.20...0.20
    public static let scaleRange: ClosedRange<Double> = 0.5...1.5
    public static let opacityRange: ClosedRange<Double> = 0.0...1.0

    public var assetID: String?
    public var relativePath: String?
    /// Positive values inset the border inside the slot bounds; negative values outset beyond them (`-0.20...0.20`).
    public var insetFraction: Double
    /// Uniform scale multiplier applied around the border center (`0.5...1.5`).
    public var scale: Double
    /// Border opacity (`0.0...1.0`).
    public var opacity: Double
    /// Optional hex tint color (`#RGB`, `#RRGGBB`, or `#RRGGBBAA`).
    public var tintHex: String?

    public init(
        assetID: String? = nil,
        relativePath: String? = nil,
        insetFraction: Double = 0,
        scale: Double = 1.0,
        opacity: Double = 1.0,
        tintHex: String? = nil
    ) {
        self.assetID = assetID
        self.relativePath = relativePath
        self.insetFraction = insetFraction
        self.scale = scale
        self.opacity = opacity
        self.tintHex = tintHex
    }

    public var isEmpty: Bool {
        let hasAsset = !(assetID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasPath = !(relativePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return !hasAsset && !hasPath
    }

    private enum CodingKeys: String, CodingKey {
        case assetID
        case relativePath
        case insetFraction
        case scale
        case opacity
        case tintHex
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let assetID = try container.decodeIfPresent(String.self, forKey: .assetID)
        let relativePath = try container.decodeIfPresent(String.self, forKey: .relativePath)
        let insetFraction = try container.decodeIfPresent(Double.self, forKey: .insetFraction) ?? 0
        guard insetFraction.isFinite, Self.insetRange.contains(insetFraction) else {
            throw DecodingError.dataCorruptedError(
                forKey: .insetFraction,
                in: container,
                debugDescription: "VisualBorderSpec insetFraction must be finite and within -0.20...0.20."
            )
        }
        let scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0
        guard scale.isFinite, Self.scaleRange.contains(scale) else {
            throw DecodingError.dataCorruptedError(
                forKey: .scale,
                in: container,
                debugDescription: "VisualBorderSpec scale must be finite and within 0.5...1.5."
            )
        }
        let opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        guard opacity.isFinite, Self.opacityRange.contains(opacity) else {
            throw DecodingError.dataCorruptedError(
                forKey: .opacity,
                in: container,
                debugDescription: "VisualBorderSpec opacity must be finite and within 0.0...1.0."
            )
        }
        let tintHex = try container.decodeIfPresent(String.self, forKey: .tintHex)
        if let tintHex, tintHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw DecodingError.dataCorruptedError(
                forKey: .tintHex,
                in: container,
                debugDescription: "VisualBorderSpec tintHex must not be empty when specified."
            )
        }
        self.assetID = assetID
        self.relativePath = relativePath
        self.insetFraction = insetFraction
        self.scale = scale
        self.opacity = opacity
        self.tintHex = tintHex
    }

    /// Validates finite numeric ranges and tint syntax.
    public func validationProblem() -> String? {
        guard insetFraction.isFinite, Self.insetRange.contains(insetFraction) else {
            return "insetFraction must be finite and within -0.20...0.20."
        }
        guard scale.isFinite, Self.scaleRange.contains(scale) else {
            return "scale must be finite and within 0.5...1.5."
        }
        guard opacity.isFinite, Self.opacityRange.contains(opacity) else {
            return "opacity must be finite and within 0.0...1.0."
        }
        if let tintHex, tintHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "tintHex must not be empty when specified."
        }
        return nil
    }
}

/// Optional surface backdrop rendered behind a slot or custom overlay part inside its clipped shape.
public enum CompositeBackdropStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case frostedGlass
    case darkCard

    public var displayName: String {
        switch self {
        case .none: "None"
        case .frostedGlass: "Frosted Glass"
        case .darkCard: "Dark Card"
        }
    }
}

// MARK: - Custom Overlay Parts (Image & Text)

/// Styling and typography specification for a custom `.text` `CompositeOverlayPart`.
public struct CompositeOverlayTextSpec: Codable, Hashable, Sendable {
    public var text: String
    public var fontName: String
    public var fontAssetPath: String?
    /// Font size expressed as a fraction of the part's height (`> 0...1.0`, default `0.18`).
    public var fontScale: Double
    public var fontWeight: String?
    public var textColorHex: String
    public var alignment: TextOverlay.Alignment
    public var backgroundHex: String?
    public var backgroundCornerFraction: Double
    public var paddingFraction: Double

    public init(
        text: String,
        fontName: String = "HelveticaNeue-Bold",
        fontAssetPath: String? = nil,
        fontScale: Double = 0.18,
        fontWeight: String? = nil,
        textColorHex: String = "#FFFFFF",
        alignment: TextOverlay.Alignment = .center,
        backgroundHex: String? = nil,
        backgroundCornerFraction: Double = 0.18,
        paddingFraction: Double = 0.16
    ) {
        self.text = text
        self.fontName = fontName
        self.fontAssetPath = fontAssetPath
        self.fontScale = fontScale
        self.fontWeight = fontWeight
        self.textColorHex = textColorHex
        self.alignment = alignment
        self.backgroundHex = backgroundHex
        self.backgroundCornerFraction = backgroundCornerFraction
        self.paddingFraction = paddingFraction
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case fontName
        case fontAssetPath
        case fontScale
        case fontWeight
        case textColorHex
        case alignment
        case backgroundHex
        case backgroundCornerFraction
        case paddingFraction
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.text = try container.decode(String.self, forKey: .text)
        self.fontName = try container.decodeIfPresent(String.self, forKey: .fontName) ?? "HelveticaNeue-Bold"
        self.fontAssetPath = try container.decodeIfPresent(String.self, forKey: .fontAssetPath)
        let fontScale = try container.decodeIfPresent(Double.self, forKey: .fontScale) ?? 0.18
        guard fontScale.isFinite, fontScale > 0, fontScale <= 1.0 else {
            throw DecodingError.dataCorruptedError(
                forKey: .fontScale,
                in: container,
                debugDescription: "CompositeOverlayTextSpec fontScale must be finite and within (0, 1.0]."
            )
        }
        self.fontScale = fontScale
        self.fontWeight = try container.decodeIfPresent(String.self, forKey: .fontWeight)
        let textColorHex = try container.decodeIfPresent(String.self, forKey: .textColorHex) ?? "#FFFFFF"
        guard !textColorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .textColorHex,
                in: container,
                debugDescription: "CompositeOverlayTextSpec textColorHex must not be empty."
            )
        }
        self.textColorHex = textColorHex
        self.alignment = try container.decodeIfPresent(TextOverlay.Alignment.self, forKey: .alignment) ?? .center
        self.backgroundHex = try container.decodeIfPresent(String.self, forKey: .backgroundHex)
        let bgCorner = try container.decodeIfPresent(Double.self, forKey: .backgroundCornerFraction) ?? 0.18
        guard bgCorner.isFinite, (0.0...0.5).contains(bgCorner) else {
            throw DecodingError.dataCorruptedError(
                forKey: .backgroundCornerFraction,
                in: container,
                debugDescription: "CompositeOverlayTextSpec backgroundCornerFraction must be finite and within 0...0.5."
            )
        }
        self.backgroundCornerFraction = bgCorner
        let padding = try container.decodeIfPresent(Double.self, forKey: .paddingFraction) ?? 0.16
        guard padding.isFinite, (0.0...0.45).contains(padding) else {
            throw DecodingError.dataCorruptedError(
                forKey: .paddingFraction,
                in: container,
                debugDescription: "CompositeOverlayTextSpec paddingFraction must be finite and within 0...0.45."
            )
        }
        self.paddingFraction = padding
    }

    public func validationProblem() -> String? {
        guard !fontName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "fontName must not be empty."
        }
        guard fontScale.isFinite, fontScale > 0, fontScale <= 1.0 else {
            return "fontScale must be finite and within (0, 1.0]."
        }
        guard !textColorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "textColorHex must not be empty."
        }
        if let backgroundHex, backgroundHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "backgroundHex must not be empty when specified."
        }
        guard backgroundCornerFraction.isFinite, (0.0...0.5).contains(backgroundCornerFraction) else {
            return "backgroundCornerFraction must be finite and within 0...0.5."
        }
        guard paddingFraction.isFinite, (0.0...0.45).contains(paddingFraction) else {
            return "paddingFraction must be finite and within 0...0.45."
        }
        return nil
    }
}

extension CompositeLayout {
    /// Pictures placed on the layout whose files are gone.
    public func missingImagePaths() -> [String] {
        (customParts ?? []).compactMap { part in
            guard case let .image(path, _) = part.content, !part.isHidden,
                  !FileManager.default.fileExists(atPath: RecordLayoutAssetStore.resolveAssetURL(path).path)
            else { return nil }
            return path
        }
    }
}

/// User-added standalone image or text overlay layer rendered alongside `CompositeSlot`s in unified Z-order.
public struct CompositeOverlayPart: Codable, Hashable, Identifiable, Sendable {
    public enum Content: Codable, Hashable, Sendable {
        case image(path: String, fit: CompositeSlotFit = .fit)
        case text(CompositeOverlayTextSpec)

        private enum CodingKeys: String, CodingKey {
            case kind
            case path
            case fit
            case text
        }

        private enum Kind: String, Codable {
            case image
            case text
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try container.decode(Kind.self, forKey: .kind)
            switch kind {
            case .image:
                let path = try container.decode(String.self, forKey: .path)
                let fit = try container.decodeIfPresent(CompositeSlotFit.self, forKey: .fit) ?? .fit
                self = .image(path: path, fit: fit)
            case .text:
                let spec = try container.decode(CompositeOverlayTextSpec.self, forKey: .text)
                self = .text(spec)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .image(path, fit):
                try container.encode(Kind.image, forKey: .kind)
                try container.encode(path, forKey: .path)
                try container.encode(fit, forKey: .fit)
            case let .text(spec):
                try container.encode(Kind.text, forKey: .kind)
                try container.encode(spec, forKey: .text)
            }
        }
    }

    public var id: String
    public var name: String
    public var content: Content
    public var frame: CompositeRect
    public var shape: CompositeSlotShape
    public var zOrder: Int
    public var opacity: Double
    public var border: CompositeSlotBorder?
    public var shadow: CompositeSlotShadow?
    public var visualBorder: VisualBorderSpec?
    public var backdropStyle: CompositeBackdropStyle
    public var styleID: String?
    public var isMirrored: Bool
    public var isLocked: Bool
    public var isHidden: Bool

    public init(
        id: String,
        name: String,
        content: Content,
        frame: CompositeRect,
        shape: CompositeSlotShape = .rectangle,
        zOrder: Int = 10,
        opacity: Double = 1.0,
        border: CompositeSlotBorder? = nil,
        shadow: CompositeSlotShadow? = nil,
        visualBorder: VisualBorderSpec? = nil,
        backdropStyle: CompositeBackdropStyle = .none,
        styleID: String? = nil,
        isMirrored: Bool = false,
        isLocked: Bool = false,
        isHidden: Bool = false
    ) {
        self.id = id
        self.name = name
        self.content = content
        self.frame = frame
        self.shape = shape
        self.zOrder = zOrder
        self.opacity = opacity
        self.border = border
        self.shadow = shadow
        self.visualBorder = visualBorder
        self.backdropStyle = backdropStyle
        self.styleID = styleID
        self.isMirrored = isMirrored
        self.isLocked = isLocked
        self.isHidden = isHidden
    }

    /// Convenience accessor for image fit mode (text parts report `.fit`).
    public var fit: CompositeSlotFit {
        get {
            switch content {
            case let .image(_, fit):
                return fit
            case .text:
                return .fit
            }
        }
        set {
            if case let .image(path, _) = content {
                content = .image(path: path, fit: newValue)
            }
        }
    }

    public var isImage: Bool {
        if case .image = content { return true }
        return false
    }

    public var isText: Bool {
        if case .text = content { return true }
        return false
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case content
        case frame
        case shape
        case zOrder
        case zIndex
        case opacity
        case border
        case shadow
        case visualBorder
        case backdropStyle
        case styleID
        case isMirrored
        case isLocked
        case locked
        case isHidden
        case hidden
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .id,
                in: container,
                debugDescription: "CompositeOverlayPart id must not be empty."
            )
        }
        self.id = id
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        self.content = try container.decode(Content.self, forKey: .content)
        self.frame = try container.decode(CompositeRect.self, forKey: .frame)
        self.shape = try container.decodeIfPresent(CompositeSlotShape.self, forKey: .shape) ?? .rectangle
        self.zOrder = try container.decodeIfPresent(Int.self, forKey: .zOrder)
            ?? container.decodeIfPresent(Int.self, forKey: .zIndex)
            ?? 10
        let opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        guard opacity.isFinite, (0.0...1.0).contains(opacity) else {
            throw DecodingError.dataCorruptedError(
                forKey: .opacity,
                in: container,
                debugDescription: "CompositeOverlayPart opacity must be finite and within 0...1."
            )
        }
        self.opacity = opacity
        self.border = try container.decodeIfPresent(CompositeSlotBorder.self, forKey: .border)
        self.shadow = try container.decodeIfPresent(CompositeSlotShadow.self, forKey: .shadow)
        self.visualBorder = try container.decodeIfPresent(VisualBorderSpec.self, forKey: .visualBorder)
        self.backdropStyle = try container.decodeIfPresent(CompositeBackdropStyle.self, forKey: .backdropStyle) ?? .none
        self.styleID = try container.decodeIfPresent(String.self, forKey: .styleID)
        self.isMirrored = try container.decodeIfPresent(Bool.self, forKey: .isMirrored) ?? false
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
        try container.encode(name, forKey: .name)
        try container.encode(content, forKey: .content)
        try container.encode(frame, forKey: .frame)
        try container.encode(shape, forKey: .shape)
        try container.encode(zOrder, forKey: .zOrder)
        try container.encode(opacity, forKey: .opacity)
        try container.encodeIfPresent(border, forKey: .border)
        try container.encodeIfPresent(shadow, forKey: .shadow)
        try container.encodeIfPresent(visualBorder, forKey: .visualBorder)
        try container.encode(backdropStyle, forKey: .backdropStyle)
        try container.encodeIfPresent(styleID, forKey: .styleID)
        try container.encode(isMirrored, forKey: .isMirrored)
        try container.encode(isLocked, forKey: .isLocked)
        try container.encode(isHidden, forKey: .isHidden)
    }

    /// Validates identifiers, frame, shape, opacity, border/shadow/visualBorder, and content payload.
    public func validate(scope: String = "customParts") throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CompositeLayoutValidationError.emptySlotID(scope: scope)
        }
        guard frame.x.isFinite, frame.y.isFinite, frame.width.isFinite, frame.height.isFinite else {
            throw CompositeLayoutValidationError.invalidRect(
                slotID: id,
                scope: scope,
                detail: "All coordinates must be finite."
            )
        }
        guard frame.width >= 0, frame.height >= 0 else {
            throw CompositeLayoutValidationError.invalidRect(
                slotID: id,
                scope: scope,
                detail: "Width and height must be non-negative."
            )
        }
        switch shape {
        case let .rounded(cornerFraction), let .squircle(cornerFraction):
            guard cornerFraction.isFinite, cornerFraction >= 0 else {
                throw CompositeLayoutValidationError.invalidShape(
                    slotID: id,
                    scope: scope,
                    detail: "cornerFraction must be finite and non-negative."
                )
            }
        case .rectangle, .circle, .ellipse, .pill:
            break
        }
        guard opacity.isFinite, (0.0...1.0).contains(opacity) else {
            throw CompositeLayoutValidationError.invalidOpacity(
                slotID: id,
                scope: scope,
                detail: "opacity must be finite and within 0...1."
            )
        }
        if let border {
            guard border.widthFraction.isFinite, border.widthFraction >= 0 else {
                throw CompositeLayoutValidationError.invalidBorder(
                    slotID: id,
                    scope: scope,
                    detail: "widthFraction must be finite and non-negative."
                )
            }
            guard !border.colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeLayoutValidationError.invalidBorder(
                    slotID: id,
                    scope: scope,
                    detail: "colorHex must not be empty."
                )
            }
        }
        if let shadow {
            guard shadow.opacity.isFinite, (0.0...1.0).contains(shadow.opacity) else {
                throw CompositeLayoutValidationError.invalidShadow(
                    slotID: id,
                    scope: scope,
                    detail: "opacity must be finite and within 0...1."
                )
            }
            guard shadow.blurFraction.isFinite, shadow.blurFraction >= 0 else {
                throw CompositeLayoutValidationError.invalidShadow(
                    slotID: id,
                    scope: scope,
                    detail: "blurFraction must be finite and non-negative."
                )
            }
            guard shadow.offsetYFraction.isFinite else {
                throw CompositeLayoutValidationError.invalidShadow(
                    slotID: id,
                    scope: scope,
                    detail: "offsetYFraction must be finite."
                )
            }
        }
        if let visualBorder, let problem = visualBorder.validationProblem() {
            throw CompositeLayoutValidationError.invalidVisualBorder(
                slotID: id,
                scope: scope,
                detail: problem
            )
        }
        switch content {
        case let .image(path, _):
            guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeLayoutValidationError.invalidOverlayPart(
                    partID: id,
                    detail: "Image overlay path must not be empty."
                )
            }
        case let .text(spec):
            if let problem = spec.validationProblem() {
                throw CompositeLayoutValidationError.invalidOverlayPart(
                    partID: id,
                    detail: problem
                )
            }
        }
    }
}

// MARK: - Reusable Part Styles

/// Reusable visual look applied to any `CompositeSlot` or `CompositeOverlayPart` across Capture, Composite, and Stream.
public struct RecordPartStyle: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isBuiltIn: Bool
    public var shape: CompositeSlotShape?
    public var fit: CompositeSlotFit?
    public var opacity: Double?
    public var border: CompositeSlotBorder?
    public var shadow: CompositeSlotShadow?
    public var visualBorder: VisualBorderSpec?
    public var backdropStyle: CompositeBackdropStyle?

    public init(
        id: String,
        name: String,
        isBuiltIn: Bool = false,
        shape: CompositeSlotShape? = nil,
        fit: CompositeSlotFit? = nil,
        opacity: Double? = nil,
        border: CompositeSlotBorder? = nil,
        shadow: CompositeSlotShadow? = nil,
        visualBorder: VisualBorderSpec? = nil,
        backdropStyle: CompositeBackdropStyle? = nil
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.shape = shape
        self.fit = fit
        self.opacity = opacity
        self.border = border
        self.shadow = shadow
        self.visualBorder = visualBorder
        self.backdropStyle = backdropStyle
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case isBuiltIn
        case shape
        case fit
        case opacity
        case border
        case shadow
        case visualBorder
        case backdropStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.shape = try container.decodeIfPresent(CompositeSlotShape.self, forKey: .shape)
        self.fit = try container.decodeIfPresent(CompositeSlotFit.self, forKey: .fit)
        let opacity = try container.decodeIfPresent(Double.self, forKey: .opacity)
        if let opacity {
            guard opacity.isFinite, (0.0...1.0).contains(opacity) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .opacity,
                    in: container,
                    debugDescription: "RecordPartStyle opacity must be finite and within 0...1."
                )
            }
        }
        self.opacity = opacity
        self.border = try container.decodeIfPresent(CompositeSlotBorder.self, forKey: .border)
        self.shadow = try container.decodeIfPresent(CompositeSlotShadow.self, forKey: .shadow)
        self.visualBorder = try container.decodeIfPresent(VisualBorderSpec.self, forKey: .visualBorder)
        self.backdropStyle = try container.decodeIfPresent(CompositeBackdropStyle.self, forKey: .backdropStyle)
    }

    /// Validates style identifier, name, and all optional style fields.
    public func validate() throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LuttyError.message("RecordPartStyle id must not be empty.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LuttyError.message("RecordPartStyle name must not be empty.")
        }
        if let shape {
            switch shape {
            case let .rounded(fraction), let .squircle(fraction):
                guard fraction.isFinite, fraction >= 0 else {
                    throw LuttyError.message("RecordPartStyle shape cornerFraction must be finite and non-negative.")
                }
            case .rectangle, .circle, .ellipse, .pill:
                break
            }
        }
        if let opacity {
            guard opacity.isFinite, (0.0...1.0).contains(opacity) else {
                throw LuttyError.message("RecordPartStyle opacity must be finite and within 0...1.")
            }
        }
        if let border {
            guard border.widthFraction.isFinite, border.widthFraction >= 0 else {
                throw LuttyError.message("RecordPartStyle border widthFraction must be finite and non-negative.")
            }
            guard !border.colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LuttyError.message("RecordPartStyle border colorHex must not be empty.")
            }
        }
        if let shadow {
            guard shadow.opacity.isFinite, (0.0...1.0).contains(shadow.opacity),
                  shadow.blurFraction.isFinite, shadow.blurFraction >= 0,
                  shadow.offsetYFraction.isFinite else {
                throw LuttyError.message("RecordPartStyle shadow parameters are invalid.")
            }
        }
        if let visualBorder, let problem = visualBorder.validationProblem() {
            throw LuttyError.message("RecordPartStyle visualBorder is invalid: \(problem)")
        }
    }

    /// Returns a copy of `slot` styled with this preset.
    public func applying(to slot: CompositeSlot) -> CompositeSlot {
        var updated = slot
        if let shape {
            updated.shape = shape
        }
        if let fit {
            updated.fit = fit
        }
        if let opacity {
            updated.opacity = opacity
        }
        updated.border = border
        updated.shadow = shadow
        updated.hasShadow = shadow != nil
        updated.visualBorder = visualBorder
        updated.backdropStyle = backdropStyle
        updated.styleID = id
        return updated
    }

    /// Returns a copy of `part` styled with this preset.
    public func applying(to part: CompositeOverlayPart) -> CompositeOverlayPart {
        var updated = part
        if let shape {
            updated.shape = shape
        }
        if let fit {
            updated.fit = fit
        }
        if let opacity {
            updated.opacity = opacity
        }
        updated.border = border
        updated.shadow = shadow
        updated.visualBorder = visualBorder
        updated.backdropStyle = backdropStyle ?? .none
        updated.styleID = id
        return updated
    }

    /// Captures the visual appearance of `slot` as a reusable user `RecordPartStyle`.
    public static func capturing(
        from slot: CompositeSlot,
        id: String,
        name: String
    ) -> RecordPartStyle {
        let resolvedShadow: CompositeSlotShadow?
        if let explicit = slot.shadow {
            resolvedShadow = explicit
        } else if slot.hasShadow {
            resolvedShadow = CompositeSlotShadow(opacity: 0.35, blurFraction: 0.015, offsetYFraction: 0.008)
        } else {
            resolvedShadow = nil
        }
        return RecordPartStyle(
            id: id,
            name: name,
            isBuiltIn: false,
            shape: slot.shape,
            fit: slot.fit,
            opacity: slot.opacity ?? 1.0,
            border: slot.border,
            shadow: resolvedShadow,
            visualBorder: slot.visualBorder,
            backdropStyle: slot.backdropStyle ?? CompositeBackdropStyle.none
        )
    }

    /// Captures the visual appearance of `part` as a reusable user `RecordPartStyle`.
    public static func capturing(
        from part: CompositeOverlayPart,
        id: String,
        name: String
    ) -> RecordPartStyle {
        RecordPartStyle(
            id: id,
            name: name,
            isBuiltIn: false,
            shape: part.shape,
            fit: part.isImage ? part.fit : nil,
            opacity: part.opacity,
            border: part.border,
            shadow: part.shadow,
            visualBorder: part.visualBorder,
            backdropStyle: part.backdropStyle
        )
    }

    /// Look up one of the six curated built-in part styles by identifier.
    public static func builtIn(id: String) -> RecordPartStyle? {
        builtIn.first { $0.id == id }
    }

    /// Six curated built-in part style presets shipped with Layout Studio.
    public static let builtIn: [RecordPartStyle] = [
        RecordPartStyle(
            id: "minimal-dark-hairline",
            name: "Minimal Dark Hairline",
            isBuiltIn: true,
            shape: .rounded(cornerFraction: 0.04),
            fit: nil,
            opacity: 1.0,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#2A2E37"),
            shadow: nil,
            visualBorder: nil,
            backdropStyle: CompositeBackdropStyle.none
        ),
        RecordPartStyle(
            id: "soft-studio-elevation",
            name: "Soft Studio Elevation",
            isBuiltIn: true,
            shape: .rounded(cornerFraction: 0.06),
            fit: nil,
            opacity: 1.0,
            border: CompositeSlotBorder(widthFraction: 0.003, colorHex: "#FFFFFF24"),
            shadow: CompositeSlotShadow(opacity: 0.42, blurFraction: 0.022, offsetYFraction: 0.012),
            visualBorder: nil,
            backdropStyle: CompositeBackdropStyle.none
        ),
        RecordPartStyle(
            id: "broadcast-accent-ring",
            name: "Broadcast Accent Ring",
            isBuiltIn: true,
            shape: .circle,
            fit: .fill,
            opacity: 1.0,
            border: nil,
            shadow: CompositeSlotShadow(opacity: 0.35, blurFraction: 0.018, offsetYFraction: 0.008),
            visualBorder: VisualBorderSpec(
                assetID: RecordBuiltInBorders.broadcastAccentRingID,
                insetFraction: 0,
                scale: 1.0,
                opacity: 1.0
            ),
            backdropStyle: CompositeBackdropStyle.none
        ),
        RecordPartStyle(
            id: "gradient-glow-ring",
            name: "Gradient Glow Ring",
            isBuiltIn: true,
            shape: .circle,
            fit: .fill,
            opacity: 1.0,
            border: nil,
            shadow: CompositeSlotShadow(opacity: 0.45, blurFraction: 0.024, offsetYFraction: 0.006),
            visualBorder: VisualBorderSpec(
                assetID: RecordBuiltInBorders.gradientGlowRingID,
                insetFraction: -0.04,
                scale: 1.0,
                opacity: 1.0
            ),
            backdropStyle: CompositeBackdropStyle.none
        ),
        RecordPartStyle(
            id: "rounded-frosted-card",
            name: "Rounded Frosted Card",
            isBuiltIn: true,
            shape: .squircle(cornerFraction: 0.14),
            fit: nil,
            opacity: 1.0,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#FFFFFF38"),
            shadow: CompositeSlotShadow(opacity: 0.30, blurFraction: 0.020, offsetYFraction: 0.010),
            visualBorder: nil,
            backdropStyle: .frostedGlass
        ),
        RecordPartStyle(
            id: "pill-callout",
            name: "Pill Callout",
            isBuiltIn: true,
            shape: .pill,
            fit: nil,
            opacity: 1.0,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#FFFFFF2E"),
            shadow: CompositeSlotShadow(opacity: 0.32, blurFraction: 0.016, offsetYFraction: 0.008),
            visualBorder: nil,
            backdropStyle: .darkCard
        ),
    ]
}

// MARK: - Procedural Alpha-Cutout Visual Borders

/// Original procedural alpha-cutout frame generators shipped with Lutty.
///
/// Every generated border is strictly transparent (`alpha == 0`) inside its interior cutout so
/// underlying live video, camera, or screen content shows through untouched.
public enum RecordBuiltInBorders {
    public struct Descriptor: Equatable, Hashable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let isCircular: Bool

        public init(id: String, title: String, isCircular: Bool) {
            self.id = id
            self.title = title
            self.isCircular = isCircular
        }
    }

    public static let broadcastAccentRingID = "broadcast-accent-ring"
    public static let gradientGlowRingID = "gradient-glow-ring"
    public static let studioBezelRoundedID = "studio-bezel-rounded"
    public static let minimalCornerFrameID = "minimal-corner-frame"

    public static let catalog: [Descriptor] = [
        Descriptor(id: broadcastAccentRingID, title: "Broadcast Accent Ring", isCircular: true),
        Descriptor(id: gradientGlowRingID, title: "Gradient Glow Ring", isCircular: true),
        Descriptor(id: studioBezelRoundedID, title: "Studio Rounded Bezel", isCircular: false),
        Descriptor(id: minimalCornerFrameID, title: "Minimal Corner Frame", isCircular: false),
    ]

    public static var builtInIDs: [String] {
        catalog.map(\.id)
    }

    public static func title(for assetID: String) -> String? {
        catalog.first { $0.id == assetID }?.title
    }

    /// Generates an RGBA `CIImage` with a guaranteed transparent (`alpha == 0`) interior cutout for `assetID`.
    public static func borderImage(
        assetID: String,
        in size: CGSize,
        tintHex: String? = nil
    ) -> CIImage? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 2, size.height >= 2 else {
            return nil
        }
        let width = max(16, min(2048, Int(size.width.rounded())))
        let height = max(16, min(2048, Int(size.height.rounded())))
        return CompositeRasterCache.image(for: .builtInBorder(assetID: assetID, width: width, height: height, tintHex: tintHex)) {
            drawBorder(assetID: assetID, width: width, height: height, tintHex: tintHex)
        }
    }

    private static func drawBorder(assetID: String, width: Int, height: Int, tintHex: String?) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.clear(bounds)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let tint = tintHex.flatMap(CompositeRenderer.parseHexColor)

        switch assetID {
        case broadcastAccentRingID:
            drawBroadcastAccentRing(in: ctx, bounds: bounds, tint: tint)
        case gradientGlowRingID:
            drawGradientGlowRing(in: ctx, bounds: bounds, tint: tint)
        case studioBezelRoundedID:
            drawStudioBezelRounded(in: ctx, bounds: bounds, tint: tint)
        case minimalCornerFrameID:
            drawMinimalCornerFrame(in: ctx, bounds: bounds, tint: tint)
        default:
            return nil
        }

        return ctx.makeImage()
    }

    private static func makeColor(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) -> CGColor {
        CGColor(colorSpace: GradeEngine.sRGB, components: [r, g, b, a]) ?? CGColor(gray: 1, alpha: a)
    }

    private static func drawBroadcastAccentRing(
        in ctx: CGContext,
        bounds: CGRect,
        tint: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)?
    ) {
        let minDim = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let outerR = minDim * 0.495
        let ringWidth = max(2.5, minDim * 0.075)
        let innerCutoutR = max(1.0, outerR - ringWidth)

        // Outer dark bezel rim
        let outerRimRect = CGRect(
            x: center.x - outerR,
            y: center.y - outerR,
            width: outerR * 2,
            height: outerR * 2
        )
        ctx.setFillColor(makeColor(r: 0.09, g: 0.11, blue: 0.15, a: 0.96))
        ctx.fillEllipse(in: outerRimRect)

        // Accent ring band
        let accentColor: CGColor
        if let tint {
            accentColor = makeColor(r: tint.r, g: tint.g, b: tint.b, a: tint.a)
        } else {
            accentColor = makeColor(r: 0.22, g: 0.74, b: 0.97, a: 1.0) // Sky cyan #38BDF8
        }
        let accentStrokeWidth = max(1.5, ringWidth * 0.56)
        let accentRadius = outerR - ringWidth * 0.52
        ctx.setStrokeColor(accentColor)
        ctx.setLineWidth(accentStrokeWidth)
        ctx.addArc(center: center, radius: accentRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Crisp specular inner hairline
        let hairlineRadius = innerCutoutR + max(0.75, ringWidth * 0.12)
        ctx.setStrokeColor(makeColor(r: 1.0, g: 1.0, b: 1.0, a: 0.55))
        ctx.setLineWidth(max(1.0, minDim * 0.008))
        ctx.addArc(center: center, radius: hairlineRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Explicitly punch out the interior circle so alpha == 0 inside the hole.
        let cutoutRect = CGRect(
            x: center.x - innerCutoutR,
            y: center.y - innerCutoutR,
            width: innerCutoutR * 2,
            height: innerCutoutR * 2
        )
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: cutoutRect)
        ctx.restoreGState()
    }

    private static func drawGradientGlowRing(
        in ctx: CGContext,
        bounds: CGRect,
        tint: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)?
    ) {
        let minDim = min(bounds.width, bounds.height)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let outerHaloR = minDim * 0.495
        let ringOuterR = minDim * 0.475
        let ringWidth = max(2.5, minDim * 0.065)
        let innerCutoutR = max(1.0, ringOuterR - ringWidth)

        let startColor: CGColor
        let midColor: CGColor
        let endColor: CGColor
        if let tint {
            startColor = makeColor(r: tint.r, g: tint.g, b: tint.b, a: tint.a)
            midColor = makeColor(
                r: min(1, tint.r * 0.75 + 0.25),
                g: min(1, tint.g * 0.75 + 0.25),
                b: min(1, tint.b * 0.75 + 0.25),
                a: tint.a
            )
            endColor = makeColor(
                r: tint.r * 0.7,
                g: tint.g * 0.7,
                b: min(1, tint.b * 0.9 + 0.1),
                a: tint.a
            )
        } else {
            startColor = makeColor(r: 0.18, g: 0.85, b: 0.98, a: 1.0) // Cyan
            midColor = makeColor(r: 0.49, g: 0.36, b: 0.98, a: 1.0)   // Indigo-violet
            endColor = makeColor(r: 0.95, g: 0.31, b: 0.68, a: 1.0)   // Magenta-rose
        }

        // Soft outer glow halo band
        ctx.saveGState()
        let haloPath = CGMutablePath()
        haloPath.addEllipse(in: CGRect(
            x: center.x - outerHaloR,
            y: center.y - outerHaloR,
            width: outerHaloR * 2,
            height: outerHaloR * 2
        ))
        haloPath.addEllipse(in: CGRect(
            x: center.x - innerCutoutR,
            y: center.y - innerCutoutR,
            width: innerCutoutR * 2,
            height: innerCutoutR * 2
        ))
        ctx.addPath(haloPath)
        ctx.clip(using: .evenOdd)
        let haloR = tint?.r ?? 0.49
        let haloG = tint?.g ?? 0.36
        let haloB = tint?.b ?? 0.98
        let haloA = (tint?.a ?? 1.0) * 0.42
        if let haloGrad = CGGradient(
            colorsSpace: GradeEngine.sRGB,
            colors: [
                makeColor(r: haloR, g: haloG, b: haloB, a: haloA),
                makeColor(r: haloR, g: haloG, b: haloB, a: 0.0),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                haloGrad,
                startCenter: center,
                startRadius: ringOuterR * 0.96,
                endCenter: center,
                endRadius: outerHaloR,
                options: []
            )
        }
        ctx.restoreGState()

        // Main vivid gradient ring clipped to annulus
        ctx.saveGState()
        let ringPath = CGMutablePath()
        ringPath.addEllipse(in: CGRect(
            x: center.x - ringOuterR,
            y: center.y - ringOuterR,
            width: ringOuterR * 2,
            height: ringOuterR * 2
        ))
        ringPath.addEllipse(in: CGRect(
            x: center.x - innerCutoutR,
            y: center.y - innerCutoutR,
            width: innerCutoutR * 2,
            height: innerCutoutR * 2
        ))
        ctx.addPath(ringPath)
        ctx.clip(using: .evenOdd)
        if let ringGrad = CGGradient(
            colorsSpace: GradeEngine.sRGB,
            colors: [startColor, midColor, endColor] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(
                ringGrad,
                start: CGPoint(x: bounds.minX, y: bounds.maxY),
                end: CGPoint(x: bounds.maxX, y: bounds.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Guarantee interior cutout has alpha == 0.
        let cutoutRect = CGRect(
            x: center.x - innerCutoutR,
            y: center.y - innerCutoutR,
            width: innerCutoutR * 2,
            height: innerCutoutR * 2
        )
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: cutoutRect)
        ctx.restoreGState()
    }

    private static func drawStudioBezelRounded(
        in ctx: CGContext,
        bounds: CGRect,
        tint: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)?
    ) {
        let minDim = min(bounds.width, bounds.height)
        let bezelWidth = max(2.0, minDim * 0.04)
        let outerRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let cornerR = min(minDim * 0.08, min(outerRect.width, outerRect.height) * 0.5)
        let innerRect = outerRect.insetBy(dx: bezelWidth, dy: bezelWidth)
        let innerCornerR = max(0, cornerR - bezelWidth)

        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
        let innerPath = CGPath(roundedRect: innerRect, cornerWidth: innerCornerR, cornerHeight: innerCornerR, transform: nil)

        ctx.saveGState()
        let framePath = CGMutablePath()
        framePath.addPath(outerPath)
        framePath.addPath(innerPath)
        ctx.addPath(framePath)
        ctx.clip(using: .evenOdd)

        let topColor: CGColor
        let bottomColor: CGColor
        if let tint {
            topColor = makeColor(r: min(1, tint.r * 1.1), g: min(1, tint.g * 1.1), b: min(1, tint.b * 1.1), a: tint.a)
            bottomColor = makeColor(r: tint.r * 0.6, g: tint.g * 0.6, b: tint.b * 0.6, a: tint.a)
        } else {
            topColor = makeColor(r: 0.86, g: 0.89, b: 0.94, a: 0.92)
            bottomColor = makeColor(r: 0.28, g: 0.31, b: 0.38, a: 0.94)
        }
        if let grad = CGGradient(
            colorsSpace: GradeEngine.sRGB,
            colors: [topColor, bottomColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: bounds.midX, y: bounds.maxY),
                end: CGPoint(x: bounds.midX, y: bounds.minY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Explicitly clear interior rounded rectangle so alpha == 0.
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(innerPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawMinimalCornerFrame(
        in ctx: CGContext,
        bounds: CGRect,
        tint: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)?
    ) {
        let minDim = min(bounds.width, bounds.height)
        let stroke = max(2.0, minDim * 0.03)
        let inset = stroke * 0.5 + 1.0
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let arm = max(stroke * 2.0, min(rect.width, rect.height) * 0.16)

        let strokeColor: CGColor
        if let tint {
            strokeColor = makeColor(r: tint.r, g: tint.g, b: tint.b, a: tint.a)
        } else {
            strokeColor = makeColor(r: 1.0, g: 1.0, b: 1.0, a: 0.92)
        }

        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(stroke)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Bottom-left
        ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        // Bottom-right
        ctx.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        // Top-right
        ctx.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))

        // Top-left
        ctx.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - arm))

        ctx.strokePath()
    }
}

private extension RecordBuiltInBorders {
    static func makeColor(r: CGFloat, g: CGFloat, blue: CGFloat, a: CGFloat) -> CGColor {
        makeColor(r: r, g: g, b: blue, a: a)
    }
}

// MARK: - Portable Layout Asset & Font Store

/// Portable asset store managing user-imported visual borders, overlay images, custom fonts, and saved part styles.
///
/// Default root directory is `~/Library/Application Support/Lutty/Layouts/Assets/`.
/// Every method accepts an injectable root directory for deterministic unit tests and session exports.
public enum RecordLayoutAssetStore {
    private static let registeredFontPaths = OSAllocatedUnfairLock(initialState: Set<String>())
    /// Changes whenever a label's font name could start resolving to a newly registered file.
    package static var registeredFontCount: Int { registeredFontPaths.withLock { $0.count } }
    private static let supportedImageExtensions: Set<String> = [
        "png", "heic", "heif", "webp", "jpg", "jpeg", "tif", "tiff", "svg", "pdf",
    ]
    private static let supportedFontExtensions: Set<String> = [
        "ttf", "otf", "ttc", "otc",
    ]

    /// Default portable assets directory (`~/Library/Application Support/Lutty/Layouts/Assets/`).
    public static var defaultRootURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Lutty", isDirectory: true)
            .appendingPathComponent("Layouts", isDirectory: true)
            .appendingPathComponent("Assets", isDirectory: true)
    }

    /// Copies an image border/overlay asset into `<destinationDirectory>/Borders/` with a content-hashed
    /// portable filename and returns its relative path (e.g. `"Borders/neon-ring-a1b2c3d4.png"`).
    /// Vector `.svg` and `.pdf` assets are rasterized to crisp RGBA `.png` files with alpha preserved so
    /// Preview, Composite Route A, and offline Core Image export render identical pixels.
    public static func importBorderImage(
        from sourceURL: URL,
        destinationDirectory: URL? = nil
    ) throws -> String {
        let standardizedSource = sourceURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardizedSource.path, isDirectory: &isDir),
              !isDir.boolValue else {
            throw LuttyError.message("Border image file not found at '\(standardizedSource.path)'.")
        }
        let ext = standardizedSource.pathExtension.lowercased()
        let imageSource = CGImageSourceCreateWithURL(standardizedSource as CFURL, nil)
        let isDecodableRaster = imageSource.map { CGImageSourceGetCount($0) > 0 } ?? false
        guard supportedImageExtensions.contains(ext) || isDecodableRaster else {
            throw LuttyError.message("Unsupported border image format '.\(ext)'.")
        }

        let sourceData = try Data(contentsOf: standardizedSource)
        guard !sourceData.isEmpty else {
            throw LuttyError.message("Border image file '\(standardizedSource.lastPathComponent)' is empty.")
        }

        let payloadData: Data
        let finalExt: String
        if ext == "svg" || ext == "pdf" {
            guard let rasterized = rasterizeVectorAsset(at: standardizedSource) else {
                throw LuttyError.message("Could not rasterize \(ext.uppercased()) image '\(standardizedSource.lastPathComponent)'.")
            }
            guard let pngData = encodePNGData(for: rasterized) else {
                throw LuttyError.message("Could not encode rasterized image '\(standardizedSource.lastPathComponent)' as PNG.")
            }
            payloadData = pngData
            finalExt = "png"
        } else {
            guard isDecodableRaster else {
                throw LuttyError.message("Could not decode image '\(standardizedSource.lastPathComponent)'.")
            }
            payloadData = sourceData
            finalExt = ext.isEmpty ? "png" : ext
        }

        let root = (destinationDirectory ?? defaultRootURL).standardizedFileURL
        let bordersDir = root.appendingPathComponent("Borders", isDirectory: true)
        try FileManager.default.createDirectory(at: bordersDir, withIntermediateDirectories: true)

        let stem = sanitizeFilenameStem(standardizedSource.deletingPathExtension().lastPathComponent)
        let hash = shortContentHash(sourceData)
        let fileName = "\(stem)-\(hash).\(finalExt)"
        let destURL = bordersDir.appendingPathComponent(fileName)

        if !FileManager.default.fileExists(atPath: destURL.path) {
            try payloadData.write(to: destURL, options: .atomic)
        }
        return "Borders/\(fileName)"
    }

    /// Rasterizes a `.pdf` or `.svg` asset into a premultiplied RGBA8 `CGImage` preserving transparency.
    /// Returns `nil` if the file cannot be parsed or produces an empty image.
    public static func rasterizeVectorAsset(at url: URL, maxDimension: Int = 2048) -> CGImage? {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else { return nil }
        let ext = standardized.pathExtension.lowercased()
        let clampedMax = max(32, min(4096, maxDimension))

        if ext == "pdf" {
            guard let document = CGPDFDocument(standardized as CFURL),
                  let page = document.page(at: 1) else {
                return nil
            }
            var box = page.getBoxRect(.cropBox)
            if box.isEmpty || box.width <= 0 || box.height <= 0 {
                box = page.getBoxRect(.mediaBox)
            }
            guard !box.isEmpty, box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else {
                return nil
            }
            let rotation = ((page.rotationAngle % 360) + 360) % 360
            let isQuarterTurn = (rotation == 90 || rotation == 270)
            let effectiveW = isQuarterTurn ? box.height : box.width
            let effectiveH = isQuarterTurn ? box.width : box.height
            let longEdge = max(effectiveW, effectiveH)
            let targetLong = min(CGFloat(clampedMax), max(longEdge * 2.0, min(CGFloat(clampedMax), 512.0)))
            let scale = targetLong / longEdge
            let pixelW = max(1, min(clampedMax, Int((effectiveW * scale).rounded())))
            let pixelH = max(1, min(clampedMax, Int((effectiveH * scale).rounded())))
            guard let ctx = CGContext(
                data: nil,
                width: pixelW,
                height: pixelH,
                bitsPerComponent: 8,
                bytesPerRow: pixelW * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            let destRect = CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH))
            ctx.clear(destRect)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.interpolationQuality = .high
            ctx.saveGState()
            // `CGPDFPage.getDrawingTransform` never scales up when the PDF box is smaller than `destRect`,
            // so map `box` directly onto `destRect` (honoring page rotation and non-zero box origins).
            let fitScale = min(destRect.width / effectiveW, destRect.height / effectiveH)
            ctx.translateBy(x: destRect.midX, y: destRect.midY)
            if rotation != 0 {
                ctx.rotate(by: CGFloat(-rotation) * .pi / 180.0)
            }
            ctx.scaleBy(x: fitScale, y: fitScale)
            ctx.translateBy(x: -box.midX, y: -box.midY)
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            return ctx.makeImage()
        }

        if ext == "svg" {
            #if canImport(AppKit)
            guard let nsImage = NSImage(contentsOf: standardized),
                  nsImage.isValid,
                  !nsImage.representations.isEmpty else {
                return nil
            }
            var rawSize = nsImage.size
            if rawSize.width <= 0 || rawSize.height <= 0 {
                if let rep = nsImage.representations.first, rep.size.width > 0, rep.size.height > 0 {
                    rawSize = rep.size
                }
            }
            guard rawSize.width.isFinite, rawSize.height.isFinite, rawSize.width > 0, rawSize.height > 0 else {
                return nil
            }
            let longEdge = max(rawSize.width, rawSize.height)
            let targetLong = min(CGFloat(clampedMax), max(longEdge * 2.0, min(CGFloat(clampedMax), 512.0)))
            let scale = targetLong / longEdge
            let pixelW = max(1, min(clampedMax, Int((rawSize.width * scale).rounded())))
            let pixelH = max(1, min(clampedMax, Int((rawSize.height * scale).rounded())))
            guard let ctx = CGContext(
                data: nil,
                width: pixelW,
                height: pixelH,
                bitsPerComponent: 8,
                bytesPerRow: pixelW * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            let destRect = CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH))
            ctx.clear(destRect)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.interpolationQuality = .high
            let nsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            nsImage.draw(in: destRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
            return ctx.makeImage()
            #else
            return nil
            #endif
        }

        return nil
    }

    /// Encodes a `CGImage` as PNG `Data`.
    public static func encodePNGData(for cgImage: CGImage) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    /// Copies a `.ttf`/`.otf`/`.ttc`/`.otc` font file into `<destinationDirectory>/Fonts/`, registers it
    /// process-wide via CoreText, and returns its relative path plus discovered PostScript name (if available).
    public static func importFont(
        from sourceURL: URL,
        destinationDirectory: URL? = nil
    ) throws -> (relativePath: String, postScriptName: String?) {
        let standardizedSource = sourceURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardizedSource.path, isDirectory: &isDir),
              !isDir.boolValue else {
            throw LuttyError.message("Font file not found at '\(standardizedSource.path)'.")
        }

        let ext = standardizedSource.pathExtension.lowercased()
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(standardizedSource as CFURL) as? [CTFontDescriptor] ?? []
        guard supportedFontExtensions.contains(ext) || !descriptors.isEmpty else {
            throw LuttyError.message("Unsupported font format '.\(ext)': expected .ttf, .otf, .ttc, or .otc.")
        }

        let data = try Data(contentsOf: standardizedSource)
        guard !data.isEmpty else {
            throw LuttyError.message("Font file '\(standardizedSource.lastPathComponent)' is empty.")
        }

        let root = (destinationDirectory ?? defaultRootURL).standardizedFileURL
        let fontsDir = root.appendingPathComponent("Fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: fontsDir, withIntermediateDirectories: true)

        let stem = sanitizeFilenameStem(standardizedSource.deletingPathExtension().lastPathComponent)
        let hash = shortContentHash(data)
        let finalExt = ext.isEmpty ? "ttf" : ext
        let fileName = "\(stem)-\(hash).\(finalExt)"
        let destURL = fontsDir.appendingPathComponent(fileName)

        if !FileManager.default.fileExists(atPath: destURL.path) {
            try data.write(to: destURL, options: .atomic)
        }

        _ = registerFontIfNeeded(at: destURL)
        let psName = descriptors.compactMap { descriptor in
            CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
        }.first

        return (relativePath: "Fonts/\(fileName)", postScriptName: psName)
    }

    /// Resolves a portable asset path against `baseDirectory` (falling back to `defaultRootURL`).
    public static func resolveAssetURL(_ rawPath: String, relativeTo baseDirectory: URL? = nil) -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL
        }
        if let baseDirectory {
            let direct = baseDirectory.appendingPathComponent(trimmed).standardizedFileURL
            if FileManager.default.fileExists(atPath: direct.path) {
                return direct
            }
            let nested = baseDirectory
                .appendingPathComponent("Assets", isDirectory: true)
                .appendingPathComponent(trimmed)
                .standardizedFileURL
            if FileManager.default.fileExists(atPath: nested.path) {
                return nested
            }
            let shared = defaultRootURL.appendingPathComponent(trimmed).standardizedFileURL
            if FileManager.default.fileExists(atPath: shared.path) {
                return shared
            }
            return direct
        }
        return defaultRootURL.appendingPathComponent(trimmed).standardizedFileURL
    }

    /// Registers a local font file with CoreText for the current process if not already registered.
    @discardableResult
    public static func registerFontIfNeeded(at url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let key = standardized.path
        let alreadyRegistered = registeredFontPaths.withLock { $0.contains(key) }
        if alreadyRegistered {
            return true
        }
        guard FileManager.default.fileExists(atPath: key) else {
            return false
        }
        var cfError: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(standardized as CFURL, .process, &cfError)
        let succeeded: Bool
        if registered {
            succeeded = true
        } else if let error = cfError?.takeRetainedValue() {
            let nsError = error as Error as NSError
            succeeded = nsError.code == CTFontManagerError.alreadyRegistered.rawValue
        } else {
            succeeded = false
        }
        if succeeded {
            registeredFontPaths.withLock { _ = $0.insert(key) }
        }
        return succeeded
    }

    /// Returns sorted available system font family names via CoreText.
    public static func systemFontNames() -> [String] {
        guard let raw = CTFontManagerCopyAvailableFontFamilyNames() as? [String] else {
            return []
        }
        return Array(Set(raw)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - User Style Catalog Persistence

    /// Default JSON catalog path for user-saved `RecordPartStyle` presets.
    public static var defaultStylesCatalogURL: URL {
        defaultRootURL
            .deletingLastPathComponent()
            .appendingPathComponent("part-styles.json")
    }

    /// Loads user-saved `RecordPartStyle` presets from `url` (returns `[]` when the file does not exist).
    public static func loadUserStyles(from url: URL? = nil) throws -> [RecordPartStyle] {
        let target = (url ?? defaultStylesCatalogURL).standardizedFileURL
        guard FileManager.default.fileExists(atPath: target.path) else {
            return []
        }
        let data = try Data(contentsOf: target)
        guard !data.isEmpty else { return [] }
        return try JSONDecoder().decode([RecordPartStyle].self, from: data)
    }

    /// Atomically saves user-created `RecordPartStyle` presets to `url`.
    public static func saveUserStyles(_ styles: [RecordPartStyle], to url: URL? = nil) throws {
        for style in styles {
            try style.validate()
        }
        let target = (url ?? defaultStylesCatalogURL).standardizedFileURL
        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(styles)
        data.append(0x0A)
        try data.write(to: target, options: .atomic)
    }

    // MARK: - User Named Layouts & Capture Active Layout Persistence

    /// Default JSON catalog path for user-saved named `CompositeLayout` templates.
    public static var defaultUserLayoutsURL: URL {
        defaultRootURL
            .deletingLastPathComponent()
            .appendingPathComponent("user-layouts.json")
    }

    /// Loads user-saved named `CompositeLayout` templates from `url` (returns `[]` when absent).
    public static func loadUserLayouts(from url: URL? = nil) throws -> [CompositeLayout] {
        let target = (url ?? defaultUserLayoutsURL).standardizedFileURL
        guard FileManager.default.fileExists(atPath: target.path) else {
            return []
        }
        let data = try Data(contentsOf: target)
        guard !data.isEmpty else { return [] }
        return try JSONDecoder().decode([CompositeLayout].self, from: data)
    }

    /// Atomically saves user-saved named `CompositeLayout` templates to `url`.
    public static func saveUserLayouts(_ layouts: [CompositeLayout], to url: URL? = nil) throws {
        for layout in layouts {
            try layout.validate()
        }
        let target = (url ?? defaultUserLayoutsURL).standardizedFileURL
        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(layouts)
        data.append(0x0A)
        try data.write(to: target, options: .atomic)
    }

    /// Default JSON file persisting Capture's customized active `CompositeLayout` across launches.
    public static var defaultCaptureActiveLayoutURL: URL {
        defaultRootURL
            .deletingLastPathComponent()
            .appendingPathComponent("capture-active-layout.json")
    }

    /// Loads the persisted Capture active `CompositeLayout` from `url` (returns `nil` when absent).
    public static func loadCaptureActiveLayout(from url: URL? = nil) throws -> CompositeLayout? {
        let target = (url ?? defaultCaptureActiveLayoutURL).standardizedFileURL
        guard FileManager.default.fileExists(atPath: target.path) else {
            return nil
        }
        let data = try Data(contentsOf: target)
        guard !data.isEmpty else { return nil }
        let layout = try JSONDecoder().decode(CompositeLayout.self, from: data)
        try layout.validate()
        return layout
    }

    /// Atomically saves (or clears when `nil`) Capture's customized active `CompositeLayout` at `url`.
    public static func saveCaptureActiveLayout(_ layout: CompositeLayout?, to url: URL? = nil) throws {
        let target = (url ?? defaultCaptureActiveLayoutURL).standardizedFileURL
        guard let layout else {
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            return
        }
        try layout.validate()
        let directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(layout)
        data.append(0x0A)
        try data.write(to: target, options: .atomic)
    }

    // MARK: - Private Filename Helpers

    private static func sanitizeFilenameStem(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(cleaned)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        return collapsed.isEmpty ? "asset" : String(collapsed.prefix(48))
    }

    private static func shortContentHash(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}
