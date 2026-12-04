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
