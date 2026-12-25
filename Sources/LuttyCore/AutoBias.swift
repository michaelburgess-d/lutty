import Foundation

/// An item's saved Personal Auto offset in Picture slider units.
public struct AutoBias: Codable, Equatable, Sendable {
    public enum Control: String, CaseIterable, Sendable {
        case exposure, contrast, brilliance, blackPoint, highlights, shadows, saturation, vibrance, warmth, tint

        fileprivate var keyPath: WritableKeyPath<PictureAdjustments, Double> {
            switch self {
            case .exposure: return \.exposure
            case .contrast: return \.contrast
            case .brilliance: return \.brilliance
            case .blackPoint: return \.blackPoint
            case .highlights: return \.highlights
            case .shadows: return \.shadows
            case .saturation: return \.saturation
            case .vibrance: return \.vibrance
            case .warmth: return \.warmth
            case .tint: return \.tint
            }
        }

        fileprivate var range: ClosedRange<Double> { self == .exposure ? -4...4 : -1...1 }

        fileprivate func accepts(_ offset: Double) -> Bool {
            let span = range.upperBound - range.lowerBound
            return offset.isFinite && (-span...span).contains(offset)
        }
    }

    public let offsets: [Control: Double]

    public init(offsets: [Control: Double]) throws {
        guard offsets.allSatisfy({ $0.key.accepts($0.value) }) else {
            throw LuttyError.message("Personal Auto offset exceeds the Picture control range.")
        }
        self.offsets = offsets.filter { $0.value != 0 }
    }

    public var isEmpty: Bool { offsets.isEmpty }

    public static func difference(from baseline: PictureAdjustments, to adjusted: PictureAdjustments) throws -> Self {
        try Self(offsets: Dictionary(uniqueKeysWithValues: Control.allCases.map { control in
            let keyPath = control.keyPath
            let before = PictureAdjustments.clamp(baseline[keyPath: keyPath], to: control.range)
            let after = PictureAdjustments.clamp(adjusted[keyPath: keyPath], to: control.range)
            return (control, after - before)
        }))
    }

    public func applying(to picture: PictureAdjustments) -> PictureAdjustments {
        var result = picture
        for (control, offset) in offsets {
            let keyPath = control.keyPath
            let base = PictureAdjustments.clamp(picture[keyPath: keyPath], to: control.range)
            result[keyPath: keyPath] = PictureAdjustments.clamp(base + offset, to: control.range)
        }
        return result
    }

    /// Resets every control that Personal Auto carries back to its clamped value in `baseline`, leaving
    /// unrelated Picture fields untouched.
    public static func resetControls(
        in picture: PictureAdjustments,
        to baseline: PictureAdjustments
    ) -> PictureAdjustments {
        var result = picture
        for control in Control.allCases {
            let keyPath = control.keyPath
            result[keyPath: keyPath] = PictureAdjustments.clamp(baseline[keyPath: keyPath], to: control.range)
        }
        return result
    }

    /// Applies only the offsets belonging to `controls` (used by Auto Adjust and Enhance picture steps),
    /// clamping each shifted value to its legal slider range and rounding to `control.step` so sliders remain clean.
    public func applying(
        to picture: PictureAdjustments,
        onlyControls controls: Set<StyleAutoControl>
    ) -> PictureAdjustments {
        guard !offsets.isEmpty, !controls.isEmpty else { return picture }
        var result = picture
        for styleControl in StyleAutoControl.allCases where controls.contains(styleControl) {
            let biasControl = Self.control(for: styleControl)
            guard let offset = offsets[biasControl], offset != 0 else { continue }
            let keyPath = styleControl.keyPath
            let base = PictureAdjustments.clamp(result[keyPath: keyPath], to: biasControl.range)
            let shifted = PictureAdjustments.clamp(base + offset, to: biasControl.range)
            let rounded = StyleControlScale.multiple((shifted / styleControl.step).rounded(), of: styleControl.step)
            result[keyPath: keyPath] = PictureAdjustments.clamp(rounded, to: biasControl.range)
        }
        return result
    }

    private static func control(for styleControl: StyleAutoControl) -> Control {
        switch styleControl {
        case .exposure: .exposure
        case .brilliance: .brilliance
        case .contrast: .contrast
        case .highlights: .highlights
        case .shadows: .shadows
        case .blackPoint: .blackPoint
        case .vibrance: .vibrance
        case .warmth: .warmth
        case .tint: .tint
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let values = try container.decode([String: Double].self)
        var offsets: [Control: Double] = [:]
        for (key, value) in values {
            guard let control = Control(rawValue: key), control.accepts(value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Personal Auto control or offset.")
            }
            offsets[control] = value
        }
        try self.init(offsets: offsets)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: offsets.map { ($0.key.rawValue, $0.value) }))
    }
}

/// Shared by workflows and recipes. An omitted field keeps the target offset, null clears it,
/// and a sparse slider object replaces it.
package struct AutoBiasChange: Encodable, Equatable, Sendable {
    package let value: AutoBias?

    package init(value: AutoBias?) {
        self.value = value
    }

    package init?<Key: CodingKey>(from fields: KeyedDecodingContainer<Key>, forKey key: Key) throws {
        guard fields.contains(key) else { return nil }
        value = try fields.decodeIfPresent(AutoBias.self, forKey: key)
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}
