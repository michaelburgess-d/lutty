import Foundation

/// Configured defaults for new style and adjustment mask brushes (`Settings › Editing › Brushes`, Plan 34).
public struct StyleBrushDefaults: Equatable, Sendable {
    public var size: Double
    public var hardness: Double
    public var feather: Double

    public static let sizeKey = "editing.brush.defaultSize"
    public static let hardnessKey = "editing.brush.defaultHardness"
    public static let featherKey = "editing.brush.defaultFeather"
    public static let allKeys = [sizeKey, hardnessKey, featherKey]

    public static let sizeRange: ClosedRange<Double> = 0.005...0.2
    public static let hardnessRange: ClosedRange<Double> = 0...1
    public static let featherRange: ClosedRange<Double> = 0...1

    public static let factory = StyleBrushDefaults(size: 0.05, hardness: 0.75, feather: 0.20)

    public init(
        size: Double = StyleBrushDefaults.factory.size,
        hardness: Double = StyleBrushDefaults.factory.hardness,
        feather: Double = StyleBrushDefaults.factory.feather
    ) {
        self.size = Self.clamped(size, to: Self.sizeRange, fallback: 0.05)
        self.hardness = Self.clamped(hardness, to: Self.hardnessRange, fallback: 0.75)
        self.feather = Self.clamped(feather, to: Self.featherRange, fallback: 0.20)
    }

    public init(store: SettingsStore) {
        self.init(
            size: store.double(for: Self.sizeKey),
            hardness: store.double(for: Self.hardnessKey),
            feather: store.double(for: Self.featherKey)
        )
    }

    /// Rounds to 3 decimal places so stepped slider values returning to a factory default match the
    /// registry literal exactly and clear the override, normalizing `-0.0` to `0`.
    public static func snap(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        let rounded = (value * 1000).rounded() / 1000
        return rounded == 0 ? 0 : rounded
    }

    /// A live value still equal to the old default follows the new one; a manually moved value is kept.
    public static func rebase(_ live: Double, from old: Double, to new: Double) -> Double {
        abs(live - old) < 1e-9 ? new : live
    }

    private static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}
