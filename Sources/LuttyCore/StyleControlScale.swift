import Foundation

/// Maps a Style Control slider's travel to the value it saves. Travel near neutral moves the value slowly and
/// travel toward either end moves it faster, so small corrections are easy while the full range stays reachable.
///
/// The saved value is unchanged: it is the same normalized unit as before (stops for Exposure, -1...1 or 0...1
/// for the rest). Only the slider's position is reshaped. On each side of neutral the value is
/// `neutral + span * (a * t + (1 - a) * t^3)` for a travel fraction `t`, where `a` is the slope at neutral
/// relative to a linear slider. The curve is strictly increasing, meets both ends exactly and is inverted in
/// closed form, so a saved value always shows at the same position.
public struct StyleControlScale: Equatable, Sendable {
    public let range: ClosedRange<Double>
    public let neutral: Double
    /// Slope at neutral relative to a linear slider, in (0, 1]. 1 is linear.
    public let neutralSlope: Double

    public init(range: ClosedRange<Double>, neutral: Double = 0, neutralSlope: Double = 0.35) {
        self.range = range
        self.neutral = min(range.upperBound, max(range.lowerBound, neutral))
        self.neutralSlope = min(1, max(0.05, neutralSlope))
    }

    /// The value saved for a slider position. Positions use the same bounds as values.
    public func value(forPosition position: Double) -> Double {
        guard position.isFinite else { return neutral }
        let clamped = min(range.upperBound, max(range.lowerBound, position))
        if clamped >= neutral {
            let span = range.upperBound - neutral
            guard span > 0 else { return neutral }
            return min(range.upperBound, neutral + span * shape((clamped - neutral) / span))
        }
        let span = neutral - range.lowerBound
        guard span > 0 else { return neutral }
        return max(range.lowerBound, neutral - span * shape((neutral - clamped) / span))
    }

    /// The slider position that shows a saved value. Values outside the range show at the nearer end.
    public func position(forValue value: Double) -> Double {
        guard value.isFinite else { return neutral }
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        if clamped >= neutral {
            let span = range.upperBound - neutral
            guard span > 0 else { return neutral }
            return min(range.upperBound, neutral + span * inverse((clamped - neutral) / span))
        }
        let span = neutral - range.lowerBound
        guard span > 0 else { return neutral }
        return max(range.lowerBound, neutral - span * inverse((neutral - clamped) / span))
    }

    /// Rounds a value to the control's increment, counted from neutral, so 0.1 is saved as 0.1.
    public func snapped(_ value: Double, step: Double) -> Double {
        guard value.isFinite else { return neutral }
        guard step > 0, step.isFinite else { return min(range.upperBound, max(range.lowerBound, value)) }
        let snapped = neutral + Self.multiple(((value - neutral) / step).rounded(), of: step)
        return min(range.upperBound, max(range.lowerBound, snapped))
    }

    /// `count * step`, computed as `count / (1 / step)` when the step divides one evenly, so 57 steps of 0.01 save
    /// as 0.57 rather than 0.5700000000000001.
    public static func multiple(_ count: Double, of step: Double) -> Double {
        let divisions = 1 / step
        let whole = divisions.rounded()
        return whole >= 1 && abs(divisions - whole) < 1e-9 ? count / whole : count * step
    }

    /// The next value on the increment grid in the given direction, for arrow keys and accessibility actions.
    /// A value between grid points moves to the adjacent grid point, so keys never skip past a value.
    public func nudged(_ value: Double, by steps: Int, step: Double) -> Double {
        guard steps != 0, step > 0, step.isFinite else { return value }
        let current = value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : neutral
        let index = (current - neutral) / step
        let tolerance = 1e-7
        let base = steps > 0 ? (index + tolerance).rounded(.down) : (index - tolerance).rounded(.up)
        // Rebuild the result from an integer multiple so repeated presses do not accumulate rounding error.
        let next = neutral + Self.multiple(base + Double(steps), of: step)
        return min(range.upperBound, max(range.lowerBound, next))
    }

    private func shape(_ t: Double) -> Double {
        if t >= 1 { return 1 }
        if t <= 0 { return 0 }
        let a = neutralSlope
        return a * t + (1 - a) * t * t * t
    }

    /// Solves (1 - a) t^3 + a t = u for t in [0, 1]. The cubic is strictly increasing, so Cardano's formula
    /// has exactly one real root.
    private func inverse(_ u: Double) -> Double {
        if u >= 1 { return 1 }
        if u <= 0 { return 0 }
        let a = neutralSlope
        guard a < 1 else { return min(1, max(0, u)) }
        let p = a / (1 - a)
        let q = -u / (1 - a)
        let discriminant = (q / 2) * (q / 2) + (p / 3) * (p / 3) * (p / 3)
        let root = discriminant.squareRoot()
        let t = cbrt(-q / 2 + root) + cbrt(-q / 2 - root)
        return min(1, max(0, t))
    }
}

public extension StyleControlScale {
    /// Exposure, in stops, from -4 to +4.
    static let exposure = StyleControlScale(range: -4...4)
    /// Controls that run from -1 to +1 with neutral in the middle.
    static let bipolar = StyleControlScale(range: -1...1)
    /// Controls that run from 0 (off) to 1.
    static let amount = StyleControlScale(range: 0...1)
}
