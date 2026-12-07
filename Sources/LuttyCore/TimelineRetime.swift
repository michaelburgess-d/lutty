import CoreMedia

/// Source time advanced per unit of edited time.
public struct RationalRate: Equatable, Sendable {
    public let numerator: Int32
    public let denominator: Int32

    public init?(numerator: Int32, denominator: Int32) {
        guard numerator > 0, denominator > 0,
              Int64(numerator) * 10 >= Int64(denominator),
              Int64(numerator) <= Int64(denominator) * 16 else { return nil }
        let divisor = Int32(TimelineTimeMath.gcd(UInt64(numerator), UInt64(denominator)))
        self.numerator = numerator / divisor
        self.denominator = denominator / divisor
    }

    public var isUnit: Bool { numerator == denominator }
    public var value: Double { Double(numerator) / Double(denominator) }

    func sourceTime(at time: CMTime, editedStart: CMTime, sourceStart: CMTime) -> CMTime {
        TimelineTimeMath.offset(sourceStart, from: editedStart, to: time,
                                multiplier: numerator, divisor: denominator)
    }

    func editedTime(at time: CMTime, sourceStart: CMTime, editedStart: CMTime) -> CMTime {
        TimelineTimeMath.offset(editedStart, from: sourceStart, to: time,
                                multiplier: denominator, divisor: numerator)
    }
}

package enum TimelineTimeMath {
    package static func isTimelineTime(_ time: CMTime) -> Bool {
        time.isNumeric && time.timescale > 0 && time.epoch == 0
    }

    package static func isExactTime(_ time: CMTime) -> Bool {
        isTimelineTime(time) && !time.hasBeenRounded
    }

    /// Starts at the tick displayed at the supplied time and pins to the half-open output range.
    package static func steppedOutputTime(from time: CMTime, by frames: Int, end: CMTime, step: CMTime) -> CMTime? {
        guard isTimelineTime(time), isExactTime(end), end > .zero,
              isExactTime(step), step > .zero else { return nil }

        func gridPosition(of time: CMTime) -> (index: UInt64, onGrid: Bool)? {
            let product = UInt64(time.value).multipliedFullWidth(by: UInt64(step.timescale))
            let scale = UInt64(time.timescale)
            guard product.high < scale else { return nil }
            let ticks = scale.dividingFullWidth(product)
            let frame = UInt64(step.value)
            return (ticks.quotient / frame, ticks.remainder == 0 && ticks.quotient % frame == 0)
        }

        guard let limit = gridPosition(of: end),
              let cursor = gridPosition(of: min(max(time, .zero), end)) else { return nil }
        let last = limit.onGrid ? limit.index - 1 : limit.index
        let current = min(cursor.index, last)
        let distance = UInt64(frames.magnitude)
        let target = frames >= 0 ? current + min(distance, last - current) : current - min(distance, current)
        let (ticks, overflow) = target.multipliedReportingOverflow(by: UInt64(step.value))
        guard !overflow, let value = Int64(exactly: ticks) else { return nil }
        return CMTime(value: value, timescale: step.timescale)
    }

    fileprivate static func gcd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        var a = lhs
        var b = rhs
        while b != 0 {
            (a, b) = (b, a % b)
        }
        return a
    }

    package static func add(_ lhs: CMTime, _ rhs: CMTime) -> CMTime {
        offset(lhs, from: .zero, to: rhs)
    }

    /// Evaluate anchor + (end - start) × multiplier/divisor, reducing before
    /// constructing a CMTime so an unrepresentable intermediate does not round a join.
    package static func offset(_ anchor: CMTime, from start: CMTime, to end: CMTime,
                       multiplier: Int32 = 1, divisor: Int32 = 1) -> CMTime {
        guard isTimelineTime(anchor), isTimelineTime(start), isTimelineTime(end) else { return .invalid }
        let delta = end - start
        let scaled = multiplier == divisor ? delta : CMTimeMultiplyByRatio(delta, multiplier: multiplier, divisor: divisor)
        let provisional = anchor + scaled
        if delta.isNumeric, !delta.hasBeenRounded, scaled.isNumeric, !scaled.hasBeenRounded,
           provisional.isNumeric, !provisional.hasBeenRounded {
            return provisional
        }

        let aScale = UInt64(anchor.timescale)
        let sScale = UInt64(start.timescale)
        let eScale = UInt64(end.timescale)
        let ratioDenominator = UInt64(divisor)
        let ratioNumerator = UInt64(multiplier)
        var positive = TimeMagnitude(value: 0)
        var negative = TimeMagnitude(value: 0)
        for (value, signReversed, factors) in [
            (anchor.value, false, [sScale, eScale, ratioDenominator]),
            (end.value, false, [aScale, sScale, ratioNumerator]),
            (start.value, true, [aScale, eScale, ratioNumerator]),
        ] {
            let term = TimeMagnitude(value: value.magnitude, factors: factors)
            if (value < 0) != signReversed { negative.add(term) }
            else { positive.add(term) }
        }
        let isNegative = positive < negative
        var magnitude = isNegative ? negative.subtracting(positive) : positive.subtracting(negative)
        var scale: UInt64 = 1
        for factor in [aScale, sScale, eScale, ratioDenominator] {
            let common = gcd(magnitude.remainder(dividingBy: factor), factor)
            magnitude.divide(by: common)
            scale *= factor / common
            guard scale <= UInt64(Int32.max) else { return provisional }
        }
        guard let value = magnitude.signedValue(negative: isNegative) else { return provisional }
        let flags: CMTimeFlags = anchor.hasBeenRounded || start.hasBeenRounded || end.hasBeenRounded
            ? [.valid, .hasBeenRounded] : .valid
        return CMTime(value: value, timescale: CMTimeScale(scale), flags: flags, epoch: 0)
    }
}

/// Three limbs suffice for a sum of three 64-bit time values multiplied by
/// three 31-bit timescales or rate components. Used only after Core Media rounds.
private struct TimeMagnitude: Comparable {
    private var limbs: [UInt64]

    init(value: UInt64, factors: [UInt64] = []) {
        limbs = [value, 0, 0]
        for factor in factors {
            var carry: UInt64 = 0
            for index in limbs.indices {
                let product = limbs[index].multipliedFullWidth(by: factor)
                let (low, overflow) = product.low.addingReportingOverflow(carry)
                limbs[index] = low
                carry = product.high + (overflow ? 1 : 0)
            }
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.limbs.reversed().lexicographicallyPrecedes(rhs.limbs.reversed())
    }

    mutating func add(_ other: Self) {
        var carry: UInt64 = 0
        for index in limbs.indices {
            let (sum, firstOverflow) = limbs[index].addingReportingOverflow(other.limbs[index])
            let (result, secondOverflow) = sum.addingReportingOverflow(carry)
            limbs[index] = result
            carry = firstOverflow || secondOverflow ? 1 : 0
        }
    }

    func subtracting(_ other: Self) -> Self {
        var result = self
        var borrow: UInt64 = 0
        for index in limbs.indices {
            let (difference, firstOverflow) = limbs[index].subtractingReportingOverflow(other.limbs[index])
            let (value, secondOverflow) = difference.subtractingReportingOverflow(borrow)
            result.limbs[index] = value
            borrow = firstOverflow || secondOverflow ? 1 : 0
        }
        return result
    }

    func remainder(dividingBy divisor: UInt64) -> UInt64 {
        limbs.reversed().reduce(0) { remainder, limb in
            divisor.dividingFullWidth((remainder, limb)).remainder
        }
    }

    mutating func divide(by divisor: UInt64) {
        guard divisor > 1 else { return }
        var remainder: UInt64 = 0
        for index in limbs.indices.reversed() {
            let result = divisor.dividingFullWidth((remainder, limbs[index]))
            limbs[index] = result.quotient
            remainder = result.remainder
        }
    }

    func signedValue(negative: Bool) -> Int64? {
        guard limbs[1] == 0, limbs[2] == 0 else { return nil }
        if negative, limbs[0] == Int64.min.magnitude { return .min }
        return Int64(exactly: limbs[0]).map { negative ? -$0 : $0 }
    }
}
